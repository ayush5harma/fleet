#!/usr/bin/perl
# Claude Code hook (PreToolUse, PostToolUse and PostToolUseFailure on Bash,
# where sc.features.phoneApproval is on): keeps what a session says a sudo is
# for, so that `phone-access approvals watch` can show it beside the request
# (docs/phone-approval.md).
#
# For a command with sudo in it: the session's id, the call's description
# (200 bytes at most) and the SHA-256 of each sudo's arguments, where the
# command line has them word for word. Never the command, a prompt or a
# transcript. A sudo built from a variable, a glob or a substitution gets no
# hash and so no reason: no guess. It prints nothing and exits 0 whatever
# happens, since it must never stop a tool call.
use strict;
use warnings;
use Fcntl qw(:DEFAULT);

my $input = do { local $/; <STDIN> } // '';
# Nearly every call ends here, before a module is loaded.
exit 0 if index($input, 'sudo') < 0;
$SIG{__WARN__} = sub { };
eval { keep($input) };
exit 0;

# The arguments after each `sudo` that stands as a command of its own with
# every word literal. Nothing at all for a line this cannot read with
# certainty.
sub literal_sudos {
    my ($line) = @_;
    # What moves where a command starts or ends: here-documents, substitutions
    # and $'...'.
    return () if $line =~ /<<|`|\$\(|\$'|<\(|>\(|=\(/;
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
        elsif ($line =~ /\G["'\\]/gc) { return () }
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

    my @found;
    for my $command (@commands) {
        my @w = @$command;
        shift @w while @w
            && ($w[0][0] =~ /^(?:then|do|else|elif|if|while|until|time|!|\{|\})\z/ || $w[0][0] =~ /^[A-Za-z_]\w*\+?=/);
        next unless @w && $w[0][0] =~ m{(?:^|/)sudo\z} && !grep { !$_->[1] } @w;
        push @found, [ map { $_->[0] } @w[ 1 .. $#w ] ];
    }
    return @found;
}

sub keep {
    my ($bytes) = @_;
    require JSON::PP;
    require Digest::SHA;
    require Encode;
    my $in = JSON::PP::decode_json($bytes);
    return unless ref $in eq 'HASH' && ($in->{tool_name} // '') eq 'Bash';
    my $call = $in->{tool_use_id} // '';
    return unless $call =~ /^[A-Za-z0-9_-]{1,100}\z/;
    my $home = $ENV{HOME} // return;
    my $dir = "$home/.cache/fleet/sudo-why";
    if (($in->{hook_event_name} // '') ne 'PreToolUse') {
        unlink "$dir/$call";
        return;
    }
    my $tool = ref $in->{tool_input} eq 'HASH' ? $in->{tool_input} : return;
    my ($session, $command, $why) = ($in->{session_id}, $tool->{command}, $tool->{description});
    return if grep { !defined $_ || ref $_ || $_ eq '' } $session, $command, $why;
    my @argv = map { Digest::SHA::sha256_hex(Encode::encode('UTF-8', join("\0", @$_))) } literal_sudos($command);
    return unless @argv;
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
    sysopen(my $f, "$dir/.$call", O_WRONLY | O_CREAT | O_EXCL, 0600) or return;
    print {$f} JSON::PP->new->utf8->canonical->encode(
        { session => $session, at => time + 0, argv => \@argv, why => $why });
    close $f or return;
    rename "$dir/.$call", "$dir/$call";
}
