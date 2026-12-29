#!/usr/bin/perl
# The user's side of a sudo approval that has to hold a lock or watch a pipe,
# which bash 3.2 cannot: `remote-access approvals watch` and `... listening`.
# Protocol: docs/phone-approval.md.
#
#   phone-approve.pl watch ROOT      hold listeners/UID.lock and print each new
#                                    request, who seems to be asking, and when
#                                    it stops waiting, until stdin ends
#   phone-approve.pl listening ROOT  exit 0 while a watcher holds that lock
#
# The lock IS the signal to helpers/pam_fleet_approve.m that a phone listens,
# so it must not outlive the phone. The kernel drops it with this process, and
# this process ends when stdin does (the ssh channel closed), when a line can
# no longer be written, or when its parent is gone.
use strict;
use warnings;
use Fcntl qw(:DEFAULT :flock);
use MIME::Base64 qw(encode_base64);
use POSIX ();
use Time::Local qw(timegm);

my ($mode, $root) = @ARGV;
die "usage: phone-approve.pl watch|listening ROOT\n" unless defined $root && $mode =~ /^(?:watch|listening)$/;
my $lock = "$root/listeners/$<.lock";

# The status an app tells apart: 4 is another watcher, 1 anything else.
sub fail { print STDERR "remote-access: $_[0]\n"; exit($_[1] // 1) }

if ($mode eq 'listening') {
    sysopen(my $f, $lock, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or exit 1;
    my @s = stat($f);
    exit 1 unless -f _ && $s[4] == $< && !($s[2] & 077);
    # A shared probe, as the module makes: it fails only against a watcher.
    exit 1 if flock($f, LOCK_SH | LOCK_NB);
    exit($!{EWOULDBLOCK} ? 0 : 1);
}

sysopen(my $held, $lock, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0600)
    or fail("cannot open $lock: $!");
my @s = stat($held);
fail("$lock is not a file of yours") unless -f _ && $s[4] == $<;
chmod(0600, $held) or fail("cannot close $lock to others: $!");
# Tried for a second: a sudo looking right now holds it shared for an instant.
my $tries = 20;
until (flock($held, LOCK_EX | LOCK_NB)) {
    fail("another 'approvals watch' is already listening for this user", 4) unless $tries--;
    select(undef, undef, undef, 0.05);
}

$| = 1;
$SIG{PIPE} = 'IGNORE';
$SIG{$_} = sub { exit 0 } for qw(HUP INT TERM);
my $parent = getppid();
# A printed request's id to when it expires, 0 once it was said to be gone.
my (%sent, $beat);

sub say_line { print "$_[0]\n" or exit 0 }

# ── Who is asking ───────────────────────────────────────────────────────
# The request carries sudo's pid and nothing about names: what follows is read
# here, as the user, from processes and files that any program of theirs can
# change. It tells requests apart and proves nothing.

# What a command prints, or nothing when it cannot run or takes over 2 s: a
# tmux server that hangs must not stop the watch.
sub output_of {
    my @cmd = @_;
    my $pid = open(my $h, '-|') // return '';
    if (!$pid) {
        open(STDIN, '<', '/dev/null');
        open(STDERR, '>', '/dev/null');
        exec { $cmd[0] } @cmd or POSIX::_exit(127);
    }
    my $out = '';
    eval {
        local $SIG{ALRM} = sub { die "slow\n" };
        alarm 2;
        local $/;
        $out = <$h> // '';
        alarm 0;
    };
    if ($@) { kill 'KILL', $pid; $out = '' }
    close $h;
    return $out;
}

# pid => its parent, terminal, start (UTC, as ps writes it and as seconds) and
# argv[0].
sub processes {
    local $ENV{TZ} = 'UTC0';
    local $ENV{LC_ALL} = 'C';
    my %month;
    @month{qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)} = (0 .. 11);
    my %ps;
    for (split /\n/, output_of($ENV{PS_BIN} || '/bin/ps', '-axo', 'pid=,ppid=,tty=,lstart=,comm=')) {
        next unless /^\s*(\d+)\s+(\d+)\s+(\S+)\s+(\w{3} (\w{3})\s+(\d+) (\d\d):(\d\d):(\d\d) (\d{4}))\s+(.*?)\s*$/;
        next unless exists $month{$5};
        my ($pid, $ppid, $tty, $text, $comm) = ($1, $2, $3, $4, $11);
        my $at = eval { timegm($9, $8, $7, $6, $month{$5}, $10) } // next;
        $text = join ' ', split ' ', $text;
        $ps{$pid} = { ppid => $ppid, tty => $tty, started => $text, at => $at, comm => $comm };
    }
    return \%ps;
}

# sudo and its ancestors, or nothing when the pid is no longer the sudo that
# asked: a reused one started after the request, or is something else. No
# parent is younger than its child, or that pid was taken since.
sub chain {
    my ($ps, $pid, $created) = @_;
    my $e = $ps->{$pid} or return ();
    return () unless $e->{comm} =~ m{(?:^|/)sudo$} && $e->{at} <= $created + 1;
    my @chain = ([$pid, $e]);
    while (@chain < 64) {
        my $up = $chain[-1][1]{ppid};
        my $parent = $up > 1 ? $ps->{$up} : undef;
        last unless $parent && $parent->{at} <= $chain[-1][1]{at};
        push @chain, [$up, $parent];
    }
    return @chain;
}

sub tool_of {
    my ($comm) = @_;
    $comm =~ s{.*/}{};
    return $comm =~ /^claude(?:\s|$)/ ? 'Claude Code' : $comm =~ /^codex(?:\s|$)/ ? 'Codex'
         : $comm =~ /^agy(?:\s|$)/ ? 'agy' : '';
}

# Claude Code writes <config>/sessions/<pid>.json for each of its processes.
# The one whose start time is that of the process with that pid now.
sub session_of {
    my ($pid, $process) = @_;
    my $home = $ENV{HOME} // return undef;
    opendir(my $d, $home) or return undef;
    for my $config (sort grep { /^\.claude/ } readdir $d) {
        sysopen(my $f, "$home/$config/sessions/$pid.json", O_RDONLY | O_NONBLOCK) or next;
        next unless -f $f;
        sysread($f, my $bytes, 65536) or next;
        my $doc = eval { JSON::PP::decode_json($bytes) };
        next unless ref $doc eq 'HASH' && defined $doc->{procStart} && !ref $doc->{procStart};
        my $start = join ' ', split ' ', $doc->{procStart};
        return $doc if $start eq $process->{started};
    }
    return undef;
}

# A JSON string of at most $cap bytes of UTF-8, with what shows nothing or
# reorders text escaped, as the module escapes the request.
sub quoted {
    my ($s, $cap) = @_;
    $s = substr((defined $s && !ref $s) ? $s : '', 0, $cap);
    chop $s while length(Encode::encode('UTF-8', $s)) > $cap;
    $s =~ s{(["\\])|([\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}\x{2800}\x{FFF0}-\x{FFFB}])}{
        if (defined $1) { "\\$1" }
        else {
            my $c = ord $2;
            $c < 0x10000 ? sprintf('\\u%04x', $c)
                : sprintf('\\u%04x\\u%04x', 0xD800 + (($c - 0x10000) >> 10), 0xDC00 + (($c - 0x10000) & 0x3FF));
        }
    }ge;
    return '"' . Encode::encode('UTF-8', $s) . '"';
}

# What the session says this sudo is for, from its hook
# (scripts/claude-sudo-why.pl): the call of that session whose command line has
# a sudo with these very arguments. A record counts if it was written before
# the asking shell started and no later call of the session had come by then.
# None, or more than one, or one whose sudos the hook could not all read, and
# nothing is said: a guess would be read as an answer.
sub why_of {
    my ($session, $request, $started) = @_;
    my $argv = $request->{argv};
    return '' unless ref $argv eq 'ARRAY' && @$argv && !$request->{truncated};
    require Digest::SHA;
    my $want = Digest::SHA::sha256_hex(Encode::encode('UTF-8', join("\0", @$argv[1 .. $#$argv])));
    my $dir = ($ENV{HOME} // return '') . '/.cache/fleet/sudo-why';
    my @s = lstat $dir;
    return '' unless @s && -d _ && $s[4] == $< && !($s[2] & 077);
    opendir(my $d, $dir) or return '';
    my $created = $request->{created} // 0;
    my @names = grep { !/^\./ } readdir $d;
    # Far more than the calls of an hour: not worth the watch's time.
    return '' if @names > 64;
    my @found;
    for my $name (@names) {
        sysopen(my $f, "$dir/$name", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
        next unless -f $f;
        sysread($f, my $bytes, 65536) or next;
        my $call = eval { JSON::PP::decode_json($bytes) };
        next unless ref $call eq 'HASH' && ($call->{session} // '') eq $session && ref $call->{argv} eq 'ARRAY';
        # From before the request, and no older than a long call runs.
        next unless ($call->{at} // 0) <= $started && ($call->{at} // 0) >= $created - 3600;
        next if $call->{retired} && $started >= $call->{retired};
        return '' if $call->{unsure};
        push @found, $call->{why} if grep { $_ eq $want } @{ $call->{argv} };
    }
    return @found == 1 ? $found[0] : '';
}

# /dev/ttysNNN => [session:window.pane, title], from the tmux server the app's
# own list of panes comes from.
sub panes {
    my %pane;
    my $tmux = $ENV{TMUX_BIN} || 'tmux';
    my $format = join "\x1f", map { "#{$_}" } qw(pane_tty session_name window_index pane_index pane_title);
    for (split /\n/, output_of($tmux, '-u', 'list-panes', '-a', '-F', $format)) {
        my ($tty, $session, $window, $index, $title) = split /\x1f/, Encode::decode('UTF-8', $_), 5;
        next unless defined $index;
        # tmux 3.8 keeps every backslash of a name or a title doubled.
        s/\\\\/\\/g for $session, $title //= '';
        $pane{$tty} = ["$session:$window.$index", $title];
    }
    return \%pane;
}

# The extra line of each new request, after all of them: the request itself
# never waits for this.
sub about {
    my @new = @_;
    require JSON::PP;
    require Encode;
    my $ps = processes();
    my $panes;
    for (@new) {
        my ($id, $bytes) = @$_;
        my $request = eval { JSON::PP::decode_json($bytes) };
        my ($tool, $session, $pane, $title, $why) = ('', '', '', '', '');
        my @chain = ref $request eq 'HASH' && ($request->{pid} // '') =~ /^\d+\z/
            ? chain($ps, $request->{pid}, $request->{created} // 0) : ();
        # The nearest agent above sudo.
        for my $depth (1 .. $#chain) {
            my ($pid, $process) = @{ $chain[$depth] };
            my $known = session_of($pid, $process);
            $tool = $known ? 'Claude Code' : tool_of($process->{comm});
            next unless $tool;
            if ($known) {
                $session = $known->{name};
                # Only for a sudo of the call's own shell: the session's child,
                # or its child's. One further down is a script's.
                $why = why_of($known->{sessionId}, $request, $chain[$depth - 1][1]{at})
                    if $depth <= 2 && defined $known->{sessionId} && !ref $known->{sessionId};
            }
            last;
        }
        # The first terminal from sudo upward is where this one shows. An agent
        # in the background has a terminal that is no pane; what is further up
        # belongs to something else, so the search ends there.
        my ($own) = grep { $_->[1]{tty} =~ /^ttys\d+$/ } @chain;
        if ($own) {
            $panes //= panes();
            ($pane, $title) = @{ $panes->{"/dev/$own->[1]{tty}"} // ['', ''] };
        }
        say_line(qq({"about":"$id","tool":) . quoted($tool, 128) . ',"session":' . quoted($session, 128)
            . ',"pane":' . quoted($pane, 128) . ',"title":' . quoted($title, 128) . ',"why":' . quoted($why, 200) . '}');
    }
}

sub requests {
    # An unreadable folder is not an empty one: ending frees the lock, and
    # sudo goes on to the other methods.
    opendir(my $d, "$root/requests") or fail("cannot read $root/requests: $!");
    my %there = map { /^([0-9a-f]{32})\.req\z/ ? ($1 => 1) : () } readdir $d;
    # Said once for each request printed here: its file went, as it does
    # however a sudo ends, or its time passed, which is all a killed one leaves.
    my $now = time;
    for my $id (sort keys %sent) {
        if ($sent{$id} && (!$there{$id} || $now > $sent{$id})) {
            say_line(qq({"gone":"$id"}));
            $sent{$id} = 0;
        }
        delete $sent{$id} unless $there{$id};
    }
    my @new;
    for my $id (sort keys %there) {
        next if exists $sent{$id};
        sysopen(my $f, "$root/requests/$id.req", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
        my @st = stat($f);
        next unless -f _ && $st[4] == $<;
        sysread($f, my $bytes, 65536) or next;
        # Every quote inside a string is escaped, so this is the key itself.
        next unless $bytes =~ /"expires":(\d+),"host":/ && $1 >= $now;
        $sent{$id} = $1;
        say_line(qq({"id":"$id","request":") . encode_base64($bytes, '') . qq("}));
        push @new, [$id, $bytes];
    }
    # A help only: nothing in it may delay or end the watch.
    eval { about(@new) } if @new;
}

while (1) {
    my $now = time;
    if (!defined $beat || $now - $beat >= 15 || $now < $beat) {
        say_line(qq({"heartbeat":$now}));
        $beat = $now;
    }
    requests();
    my $in = '';
    vec($in, fileno(STDIN), 1) = 1;
    if (select($in, undef, undef, 0.2) > 0) {
        # What the app writes here means nothing; only its end does.
        exit 0 unless sysread(STDIN, my $ignored, 4096);
    }
    exit 0 if getppid() != $parent;
}
