#!/usr/bin/perl
# The user's side of a sudo approval that has to hold a lock or watch a pipe,
# which bash 3.2 cannot: `phone-access approvals watch` and `... listening`.
# Protocol: docs/phone-approval.md.
#
#   phone-approve.pl watch ROOT      hold listeners/UID.lock and print each new
#                                    request until stdin ends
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

my ($mode, $root) = @ARGV;
die "usage: phone-approve.pl watch|listening ROOT\n" unless defined $root && $mode =~ /^(?:watch|listening)$/;
my $lock = "$root/listeners/$<.lock";

# The status an app tells apart: 4 is another watcher, 1 anything else.
sub fail { print STDERR "phone-access: $_[0]\n"; exit($_[1] // 1) }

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
    }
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
