#!/usr/bin/perl
# Claude Code hook (PreToolUse, PostToolUse and PostToolUseFailure on Bash,
# where sc.features.phoneApproval is on): keeps what a session says a sudo is
# for, so that `remote-access approvals watch` can show it beside the request
# (docs/phone-approval.md).
#
# For a command with sudo in it: the session's id, the call's description
# (200 bytes at most) and the SHA-256 of each sudo's arguments, where the
# command line has them word for word. Never the command, a prompt or a
# transcript. A sudo built from a variable, a glob or a substitution gets no
# hash; the record says so (`unsure`) and the watcher then gives no reason at
# all: no guess. Each new call of a session, with sudo or not, marks the older
# records `retired`, since a refused or interrupted call never says that it
# ended. It prints nothing and exits 0 whatever happens, since it must never
# stop a tool call.
use strict;
use warnings;
use Fcntl qw(:DEFAULT);

my $input = do { local $/; <STDIN> } // '';
my $dir = ($ENV{HOME} // '') . '/.cache/fleet/sudo-why';

sub records {
    opendir(my $d, $dir) or return ();
    return grep { !/^\./ } readdir $d;
}

# Nearly every call ends here, before a module is loaded: no sudo in it, and
# no record for it to retire.
exit 0 if index($input, 'sudo') < 0 && !records();
$SIG{__WARN__} = sub { };
eval { keep($input) };
exit 0;

# The arguments after each `sudo` that stands as a command of its own with
# every word literal, after a flag: true where the line may run a sudo whose
# arguments are not in that list.
sub literal_sudos {
    my ($line) = @_;
    # What moves where a command starts or ends: here-documents, substitutions
    # and $'...'.
    return (1) if $line =~ /<<|`|\$\(|\$'|<\(|>\(|=\(/;
    my (@commands, @words);
    my ($word, $literal, $target) = (undef, 1, 0);
    my $end_word = sub {
        return unless defined $word;
        if ($target) { $target = 0 } else { push @words, [ $word, $literal ] }
        ($word, $literal) = (undef, 1);
    };
    my $end_command = sub {
        $end_word->();
        push @commands, [@words] if @words;
        @words = ();
        $target = 0;
    };
    pos($line) = 0;
    while (pos($line) < length $line) {
        if ($line =~ /\G\\\n/gc) { }
        elsif ($line =~ /\G[ \t]+/gc) { $end_word->() }
        elsif ($line =~ /\G\\(.)/gcs) { $word .= $1 }
        elsif ($line =~ /\G'([^']*)'/gc) { $word .= $1 }
        elsif ($line =~ /\G"((?:[^"\\]|\\.)*)"/gcs) {
            my $inner = $1;
            $literal = 0 if $inner =~ /(?<!\\)(?:\\\\)*\$/;
            $inner =~ s/\\\n//g;
            $inner =~ s/\\([\$`"\\])/$1/g;
            $word .= $inner;
        }
        elsif ($line =~ /\G["'\\]/gc) { return (1) }
        elsif (!defined $word && $line =~ /\G#[^\n]*/gc) { }
        elsif ($line =~ /\G(?:&>>?|>>?[&|!]?|<[&>]?)/gc) {
            # "2>file": the number names the descriptor, it is no argument.
            ($word, $literal) = (undef, 1) if defined $word && $word =~ /^\d+\z/;
            $end_word->();
            $target = 1;
        }
        elsif ($line =~ /\G[;&|()\n]/gc) { $end_command->() }
        elsif ($line =~ /\G(.)/gcs) {
            my $c = $1;
            # What the shell may turn into other words.
            $literal = 0 if $c =~ /[\$*?\[\]^#{}]/ || (!defined $word && $c =~ /[~=]/);
            $word .= $c;
        }
    }
    $end_command->();

    my (@found, $unsure);
    for my $command (@commands) {
        my @w = @$command;
        shift @w while @w
            && ($w[0][0] =~ /^(?:then|do|else|elif|if|while|until|time|!|\{|\})\z/ || $w[0][0] =~ /^[A-Za-z_]\w*\+?=/);
        if (@w && $w[0][0] =~ m{(?:^|/)sudo\z} && !grep { !$_->[1] } @w) {
            push @found, [ map { $_->[0] } @w[ 1 .. $#w ] ];
        }
        # sudo named where it is not read above: run some other way (env,
        # xargs, sh -c, $S), or with words the shell has yet to make.
        elsif (grep { $_->[0] =~ /(?<![\w.-])sudo(?![\w.-])/ } @$command) { $unsure = 1 }
    }
    return ($unsure || !@found, @found);
}

# A description of a megabyte of accented text took 12 s to decode
# (2026-12-29): only its first 200 characters are left in the input.
sub shorten {
    my ($bytes) = @_;
    return $bytes unless $bytes =~ /"description"\s*:\s*"/g;
    my $taken = 0;
    $taken++ while $taken < 200 && $bytes =~ /\G(?:\\u[dD][89abAB][0-9a-fA-F]{2}\\u[0-9a-fA-F]{4}|\\u[0-9a-fA-F]{4}|\\.|[^"\\\x80-\xff]|[\xc0-\xff][\x80-\xbf]*)/gcs;
    my $keep = pos($bytes);
    1 while $bytes =~ /\G(?:[^"\\]+|\\.)/gcs;
    substr($bytes, $keep, pos($bytes) - $keep) = '';
    return $bytes;
}

sub write_record {
    my ($name, $record) = @_;
    my $new = "$dir/.$name.$$";
    sysopen(my $f, $new, O_WRONLY | O_CREAT | O_EXCL, 0600) or return;
    print {$f} JSON::PP->new->utf8->canonical->encode($record);
    close $f or return;
    rename $new, "$dir/$name";
}

# Marks the session's other records, once, with the time of this call. Which of
# them still counts is the watcher's to say: it knows when the asking shell
# started, and a call already running then is not ended by this one.
sub retire {
    my ($session, $call) = @_;
    for my $name (grep { $_ ne $call } records()) {
        sysopen(my $f, "$dir/$name", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
        next unless -f $f;
        my @f = stat _;
        sysread($f, my $bytes, 65536) or next;
        my $record = eval { JSON::PP->new->utf8->decode($bytes) };
        next unless ref $record eq 'HASH' && ($record->{session} // '') eq $session && !$record->{retired};
        $record->{retired} = time + 0;
        write_record($name, $record);
        # Its age, which the sweep goes by, stays its own.
        utime $f[8], $f[9], "$dir/$name";
    }
}

sub keep {
    my ($bytes) = @_;
    require JSON::PP;
    require Digest::SHA;
    require Encode;
    my $in = JSON::PP::decode_json(shorten($bytes));
    return unless ref $in eq 'HASH' && ($in->{tool_name} // '') eq 'Bash';
    my $call = $in->{tool_use_id} // '';
    return unless $call =~ /^[A-Za-z0-9_-]{1,100}\z/;
    my $home = $ENV{HOME} // return;
    if (($in->{hook_event_name} // '') ne 'PreToolUse') {
        unlink "$dir/$call";
        return;
    }
    my $tool = ref $in->{tool_input} eq 'HASH' ? $in->{tool_input} : return;
    my ($session, $command, $why) = ($in->{session_id}, $tool->{command}, $tool->{description});
    return if grep { !defined $_ || ref $_ || $_ eq '' } $session, $command;
    retire($session, $call);
    return if index($command, 'sudo') < 0;

    my ($unsure, @sudos) = literal_sudos($command);
    my @argv = map { Digest::SHA::sha256_hex(Encode::encode('UTF-8', join("\0", @$_))) } @sudos;
    $why = '' if !defined $why || ref $why;
    $why = substr($why, 0, 200);
    chop $why while length(Encode::encode('UTF-8', $why)) > 200;

    mkdir $_ for "$home/.cache", "$home/.cache/fleet";
    mkdir $dir, 0700;
    my @s = lstat $dir;
    return unless @s && -d _ && $s[4] == $<;
    chmod 0700, $dir or return;
    # A call that was refused or cut off never says that it ended.
    if (opendir(my $d, $dir)) {
        for my $name (grep { !/^\.\.?\z/ } readdir $d) {
            my @f = lstat "$dir/$name";
            unlink "$dir/$name" if @f && time - $f[9] > 3600;
        }
    }
    write_record($call,
        { session => $session, at => time + 0, argv => \@argv, why => $why, ($unsure ? (unsure => JSON::PP::true()) : ()) });
}
