#!/usr/bin/env perl
#
# zx-profile-report.pl — T-state profile report from a `jnext --profile` run.
#
# Joins the profiler histogram (stdin, one "PHYS LOGICAL TSTATES" line per
# executed instruction address) against a z88dk .map file and prints where
# the T-states went, at three levels:
#
#   module    the object file the code came from (jsp_redraw_asm, ...)
#   routine   the nearest preceding PUBLIC label, or C function (_name)
#   label     the nearest preceding label of any kind (local asm labels too)
#
# Unlike tools/get-function-heatmap.pl (functions only) this keeps the local
# asm labels, so the hot spots INSIDE an assembly routine are visible.
#
# Usage:
#   jnext --headless ... --profile --profile-output prof.dat
#   tools/zx-profile-report.pl -m build/prog.map [-n TOP] [-l] < prof.dat
#
#   -m FILE   z88dk .map file of the profiled program (required)
#   -n TOP    rows per table (default 25)
#   -l        also print the per-label table (default: module + routine)
#   -d N      divide every T-state figure by N (e.g. the iteration count)
#
# Addresses below 0x4000 are reported as module "(ROM)".
# Core Perl 5 only.

use strict;
use warnings;

my ( $map_file, $top, $labels, $div ) = ( undef, 25, 0, 1 );
while ( @ARGV ) {
    my $arg = shift @ARGV;
    if    ( $arg eq '-m' && @ARGV ) { $map_file = shift @ARGV; }
    elsif ( $arg eq '-n' && @ARGV ) { $top      = shift @ARGV; }
    elsif ( $arg eq '-d' && @ARGV ) { $div      = shift @ARGV; }
    elsif ( $arg eq '-l' )          { $labels   = 1; }
    else { die "usage: zx-profile-report.pl -m FILE.map [-n TOP] [-l] [-d N] < prof.dat\n"; }
}
die "usage: zx-profile-report.pl -m FILE.map [-n TOP] [-l] [-d N] < prof.dat\n"
    unless defined $map_file;

# ---- map: every code label ------------------------------------------------
# NAME = $ADDR ; addr, scope, def, module, section, source:line
my @syms;
open my $mfh, '<', $map_file or die "cannot open map file '$map_file': $!\n";
while ( my $line = <$mfh> ) {
    next unless $line =~ /^\s*(\S+)\s*=\s*\$([0-9A-Fa-f]+)\s*;\s*(.*)$/;
    my ( $name, $hex, $rest ) = ( $1, $2, $3 );
    my @c = split /\s*,\s*/, $rest;
    # code_* sections, and smc_* (self-modifying code, linked into the DATA area)
    next unless @c >= 5 && $c[0] eq 'addr' && $c[4] =~ /^(?:code|smc)/i;
    push @syms, {
        name   => $name,
        addr   => hex( $hex ),
        public => ( $c[1] eq 'public' ) ? 1 : 0,
        module => $c[3],
    };
}
close $mfh;
# at one address: public labels first, so a routine entry wins over a local alias
@syms = sort { $a->{addr} <=> $b->{addr} || $b->{public} <=> $a->{public} } @syms;

# for each label, the routine it belongs to: the nearest preceding label that
# is public or looks like a C function (_name; static C functions are local).
# A label in another module than that routine starts a routine of its own.
my ( $routine, $rmodule ) = ( '?', '' );
for my $s ( @syms ) {
    if ( $s->{public} || $s->{name} =~ /^_[A-Za-z]/ || $s->{module} ne $rmodule ) {
        $routine = $s->{name};
        $rmodule = $s->{module};
    }
    $s->{routine} = $routine;
}

# ---- profile: attribute each instruction address --------------------------
my ( %by_module, %by_routine, %by_label, $total );
$total = 0;
my $i = 0;
my @rows;
while ( my $line = <STDIN> ) {
    my ( undef, $logical, $t ) = split ' ', $line;
    next unless defined $t;
    push @rows, [ hex( $logical ), $t ];
}
for my $row ( sort { $a->[0] <=> $b->[0] } @rows ) {
    my ( $addr, $t ) = @$row;
    $total += $t;
    if ( $addr < 0x4000 ) {
        $by_module{'(ROM)'}  += $t;
        $by_routine{'(ROM)'} += $t;
        $by_label{'(ROM)'}   += $t;
        next;
    }
    $i++ while $i + 1 < @syms && $syms[ $i + 1 ]{addr} <= $addr;
    if ( !@syms || $syms[ $i ]{addr} > $addr ) {
        $by_module{'(unknown)'}  += $t;
        $by_routine{'(unknown)'} += $t;
        $by_label{'(unknown)'}   += $t;
        next;
    }
    my $s = $syms[ $i ];
    $by_module{ $s->{module} }                         += $t;
    $by_routine{ $s->{routine} }                       += $t;
    $by_label{ $s->{routine} . ' : ' . $s->{name} }    += $t;
}

sub table {
    my ( $title, $h ) = @_;
    printf "\n== %s ==\n", $title;
    my $n = 0;
    for my $k ( sort { $h->{$b} <=> $h->{$a} } keys %$h ) {
        last if $n++ >= $top;
        printf "  %12.1f  %5.1f%%  %s\n", $h->{$k} / $div,
            $total ? 100 * $h->{$k} / $total : 0, $k;
    }
}

printf "total T-states: %.1f%s\n", $total / $div,
    ( $div != 1 ? " (per unit; divided by $div)" : '' );
table( 'by module',  \%by_module );
table( 'by routine', \%by_routine );
table( 'by label',   \%by_label ) if $labels;
