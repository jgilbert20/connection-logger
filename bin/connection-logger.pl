#!/usr/bin/env perl

use strict;
use warnings;

use Fcntl qw(:DEFAULT :flock);
use File::Path qw(make_path);
use Getopt::Long qw(GetOptions);
use IO::Handle;
use IO::Socket::INET;
use POSIX qw(strftime);
use Time::HiRes qw(time);

my %opts = (
    config     => '/etc/connection-logger.conf',
    status_log => '/var/log/connection-logger/status.log',
    event_log  => '/var/log/connection-logger/daemon.log',
    lock_file  => '/run/connection-logger.lock',
);

GetOptions(
    'config=s'     => \$opts{config},
    'status-log=s' => \$opts{status_log},
    'event-log=s'  => \$opts{event_log},
    'lock-file=s'  => \$opts{lock_file},
) or die "Invalid arguments\n";

my $log_dir = _dirname($opts{status_log});
_ensure_directory($log_dir);
_ensure_directory(_dirname($opts{event_log}));
_ensure_directory(_dirname($opts{lock_file}));

my $event_fh = _open_append($opts{event_log});
my $lock_fh  = _open_lock($opts{lock_file}, $event_fh);

my $config = eval { _load_config($opts{config}) };
if ($@) {
    _event_log($event_fh, 'ERROR', "Config load failed: $@");
    exit 1;
}

my $status_fh = _open_append($opts{status_log});
my @results;

for my $target (@{ $config->{targets} }) {
    my $result = eval { _probe_target($target) };
    if ($@) {
        push @results, {
            name    => $target->{name},
            kind    => $target->{kind},
            target  => $target->{endpoint},
            status  => 'DOWN',
            detail  => _trim_error($@),
            latency => 'n/a',
        };
        _event_log(
            $event_fh,
            'WARN',
            sprintf('Probe crashed for %s (%s): %s', $target->{name}, $target->{endpoint}, _trim_error($@)),
        );
        next;
    }

    push @results, $result;
}

my $stamp = _timestamp();
my $summary = join ' | ', map {
    sprintf(
        '%s=%s kind=%s target=%s latency_ms=%s detail="%s"',
        $_->{name},
        $_->{status},
        $_->{kind},
        $_->{target},
        $_->{latency},
        $_->{detail},
    )
} @results;

_write_and_sync($status_fh, sprintf("%s | %s\n", $stamp, $summary));
_event_log($event_fh, 'INFO', 'Run completed');

exit 0;

sub _load_config {
    my ($path) = @_;

    open my $fh, '<', $path or die "unable to open $path: $!";

    my @targets;
    my %config = (
        default_timeout => 3,
    );

    while (my $line = <$fh>) {
        chomp $line;
        $line =~ s/\r$//;
        $line =~ s/^\s+//;
        $line =~ s/\s+$//;

        next if $line eq q{};
        next if $line =~ /^#/;

        if ($line =~ /^default_timeout\s*=\s*(\d+)$/) {
            $config{default_timeout} = $1;
            next;
        }

        my ($name, $kind, $endpoint, $port, $timeout) = split /\|/, $line, 5;
        for ($name, $kind, $endpoint, $port, $timeout) {
            $_ = q{} unless defined $_;
            s/^\s+//;
            s/\s+$//;
        }

        die "invalid config line: $line" if !$name || !$kind || !$endpoint;
        die "unsupported probe kind '$kind' in line: $line"
            if $kind ne 'icmp' && $kind ne 'tcp';

        if ($kind eq 'tcp' && !$port) {
            die "tcp targets require a port in line: $line";
        }

        push @targets, {
            name     => $name,
            kind     => $kind,
            endpoint => $endpoint,
            port     => ($port || 0),
            timeout  => ($timeout || $config{default_timeout}),
        };
    }

    close $fh;

    die "no targets defined in $path" if !@targets;

    $config{targets} = \@targets;
    return \%config;
}

sub _probe_target {
    my ($target) = @_;

    if ($target->{kind} eq 'icmp') {
        return _probe_icmp($target);
    }

    return _probe_tcp($target);
}

sub _probe_icmp {
    my ($target) = @_;

    my $timeout = int($target->{timeout} || 3);
    my @cmd = ('/bin/ping', '-n', '-q', '-c', '1', '-W', $timeout, $target->{endpoint});
    my $start = time();
    my $rc = _run_quiet(\@cmd);
    my $elapsed = sprintf('%.0f', (time() - $start) * 1000);

    if ($rc == 0) {
        return {
            name    => $target->{name},
            kind    => 'icmp',
            target  => $target->{endpoint},
            status  => 'UP',
            detail  => 'icmp_reply',
            latency => $elapsed,
        };
    }

    return {
        name    => $target->{name},
        kind    => 'icmp',
        target  => $target->{endpoint},
        status  => 'DOWN',
        detail  => "ping_exit_$rc",
        latency => 'n/a',
    };
}

sub _probe_tcp {
    my ($target) = @_;

    my $timeout = int($target->{timeout} || 3);
    my $start = time();
    my $socket = IO::Socket::INET->new(
        PeerHost => $target->{endpoint},
        PeerPort => $target->{port},
        Proto    => 'tcp',
        Timeout  => $timeout,
    );
    my $elapsed = sprintf('%.0f', (time() - $start) * 1000);

    if ($socket) {
        close $socket;
        return {
            name    => $target->{name},
            kind    => 'tcp',
            target  => $target->{endpoint} . ':' . $target->{port},
            status  => 'UP',
            detail  => 'tcp_connect_ok',
            latency => $elapsed,
        };
    }

    my $error = $@ || $! || 'connect_failed';
    $error =~ s/\s+/_/g;

    return {
        name    => $target->{name},
        kind    => 'tcp',
        target  => $target->{endpoint} . ':' . $target->{port},
        status  => 'DOWN',
        detail  => $error,
        latency => 'n/a',
    };
}

sub _run_quiet {
    my ($cmd) = @_;

    open my $null, '>', '/dev/null' or die "unable to open /dev/null: $!";

    local *STDOUT;
    local *STDERR;
    open STDOUT, '>&', $null or die "unable to redirect stdout: $!";
    open STDERR, '>&', $null or die "unable to redirect stderr: $!";

    my $rc = system { $cmd->[0] } @{$cmd};
    return ($rc == -1) ? 255 : ($rc >> 8);
}

sub _open_lock {
    my ($path, $event_fh) = @_;

    sysopen my $fh, $path, O_RDWR | O_CREAT, 0644
        or die "unable to open lock file $path: $!";

    if (!flock($fh, LOCK_EX | LOCK_NB)) {
        _event_log($event_fh, 'WARN', 'Previous run still holds lock; skipping this minute');
        exit 0;
    }

    seek $fh, 0, 0;
    truncate $fh, 0;
    print {$fh} "$$\n";
    $fh->flush;

    return $fh;
}

sub _open_append {
    my ($path) = @_;

    open my $fh, '>>', $path or die "unable to open $path for append: $!";
    $fh->autoflush(1);
    return $fh;
}

sub _write_and_sync {
    my ($fh, $line) = @_;

    print {$fh} $line or die "unable to write log line: $!";
    $fh->flush;
    if (!$fh->sync) {
        die "unable to fsync log: $!";
    }
}

sub _event_log {
    my ($fh, $level, $message) = @_;

    my $line = sprintf("%s | %s | %s\n", _timestamp(), $level, $message);
    _write_and_sync($fh, $line);
}

sub _ensure_directory {
    my ($path) = @_;
    return if !$path || -d $path;
    make_path($path, { mode => 0755 });
}

sub _dirname {
    my ($path) = @_;
    $path =~ s{/+[^/]+$}{};
    return $path;
}

sub _timestamp {
    return strftime('%Y-%m-%dT%H:%M:%S%z', localtime());
}

sub _trim_error {
    my ($error) = @_;
    $error =~ s/\s+$// if defined $error;
    return $error || 'unknown_error';
}
