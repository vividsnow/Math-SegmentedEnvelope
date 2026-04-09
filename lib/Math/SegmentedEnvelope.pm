package Math::SegmentedEnvelope;
# ABSTRACT: create/manage/evaluate segmented (curved) envelope
use strict;
use warnings;

our $VERSION = '0.02';

require XSLoader;
XSLoader::load('Math::SegmentedEnvelope', $VERSION);

use Exporter 'import';
our @EXPORT_OK = qw(env adsr asr perc concat);

sub env { __PACKAGE__->new(@_) }

sub evaluator {
    my $self = shift;
    return sub { $self->at(@_) };
}

sub adsr {
    my $class = @_ && !ref($_[0]) && $_[0] eq __PACKAGE__ ? shift : __PACKAGE__;
    my ($attack, $decay, $sustain, $release, %opts) = @_;

    $attack  //= 0.1;
    $decay   //= 0.1;
    $sustain //= 0.7;
    $release //= 0.3;

    my $peak         = $opts{peak} // 1.0;
    my $sustain_time = $opts{sustain_time} // 0.5;
    my $attack_curve  = $opts{attack_curve} // 2;
    my $decay_curve   = $opts{decay_curve} // -2;
    my $release_curve = $opts{release_curve} // -2;

    my $sustain_level = $peak * $sustain;

    my $def = [
        [0, $peak, $sustain_level, $sustain_level, 0],
        [$attack, $decay, $sustain_time, $release],
        [$attack_curve, $decay_curve, 1, $release_curve],
    ];

    $class->new($def, %opts);
}

sub perc {
    my $class = @_ && !ref($_[0]) && $_[0] eq __PACKAGE__ ? shift : __PACKAGE__;
    my ($attack, $decay, %opts) = @_;

    $attack //= 0.01;
    $decay  //= 0.5;

    my $peak         = $opts{peak} // 1.0;
    my $attack_curve = $opts{attack_curve} // 2;
    my $decay_curve  = $opts{decay_curve} // -3;

    my $def = [
        [0, $peak, 0],
        [$attack, $decay],
        [$attack_curve, $decay_curve],
    ];

    $class->new($def, %opts);
}

sub asr {
    my $class = @_ && !ref($_[0]) && $_[0] eq __PACKAGE__ ? shift : __PACKAGE__;
    my ($attack, $sustain_time, $release, %opts) = @_;

    $attack       //= 0.1;
    $sustain_time //= 0.5;
    $release      //= 0.3;

    my $peak          = $opts{peak} // 1.0;
    my $attack_curve  = $opts{attack_curve} // 2;
    my $release_curve = $opts{release_curve} // -2;

    my $def = [
        [0, $peak, $peak, 0],
        [$attack, $sustain_time, $release],
        [$attack_curve, 1, $release_curve],
    ];

    $class->new($def, %opts);
}

sub concat {
    my $class = @_ && !ref($_[0]) && $_[0] eq __PACKAGE__ ? shift : __PACKAGE__;
    my @envelopes = @_;

    return $class->new() unless @envelopes;
    return $envelopes[0] if @envelopes == 1;

    my (@levels, @durs, @curves);

    for my $i (0 .. $#envelopes) {
        my $e = $envelopes[$i];
        my $def = $e->def;

        my @e_levels = @{$def->[0]};
        my @e_durs   = @{$def->[1]};
        my @e_curves = @{$def->[2]};

        if ($i == 0) {
            # First envelope: take all levels
            push @levels, @e_levels;
        } else {
            # Subsequent envelopes: skip first level (use last from previous)
            push @levels, @e_levels[1 .. $#e_levels];
        }

        push @durs,   @e_durs;
        push @curves, @e_curves;
    }

    $class->new([[@levels], [@durs], [@curves]]);
}

sub scale {
    my ($self, $factor) = @_;
    $factor //= 1.0;

    my $def = $self->def;
    my @levels = map { $_ * $factor } @{$def->[0]};

    ref($self)->new([[@levels], [@{$def->[1]}], [@{$def->[2]}]]);
}

sub reverse {
    my ($self) = @_;

    my $def = $self->def;
    my @levels = reverse @{$def->[0]};
    my @durs   = reverse @{$def->[1]};
    my @curves = map { -$_ } reverse @{$def->[2]};

    ref($self)->new([[@levels], [@durs], [@curves]]);
}

sub delay {
    my ($self, $time) = @_;
    $time //= 0;
    return $self if $time <= 0;

    my $def = $self->def;
    my $start_level = $def->[0][0];

    my @levels = ($start_level, @{$def->[0]});
    my @durs   = ($time, @{$def->[1]});
    my @curves = (1, @{$def->[2]});

    ref($self)->new([[@levels], [@durs], [@curves]]);
}

sub blend {
    my ($self, $other, $mix, %opts) = @_;
    $mix //= 0.5;

    my $segments = $opts{segments} // 32;
    my $duration = $opts{duration} // $self->duration;

    # Sample both envelopes and blend
    my $s1 = $self->static;
    my $s2 = $other->static;
    my $d1 = $self->duration;
    my $d2 = $other->duration;

    my @levels;
    my @durs;
    my @curves;

    my $seg_dur = $duration / $segments;
    for my $i (0 .. $segments) {
        my $t = $i * $seg_dur;
        my $t1 = $d1 > 0 ? ($t / $duration) * $d1 : 0;
        my $t2 = $d2 > 0 ? ($t / $duration) * $d2 : 0;
        my $v1 = $s1->($t1);
        my $v2 = $s2->($t2);
        push @levels, $v1 * (1 - $mix) + $v2 * $mix;
    }

    for my $i (0 .. $segments - 1) {
        push @durs, $seg_dur;
        push @curves, 1;  # Linear interpolation between sampled points
    }

    ref($self)->new([[@levels], [@durs], [@curves]]);
}

package Math::SegmentedEnvelope::Static;

use overload '&{}' => sub {
    my $self = shift;
    return sub { $self->call(@_) };
}, fallback => 1;

1;

__END__

=head1 NAME

Math::SegmentedEnvelope - create/manage/evaluate segmented (curved) envelope

=head1 SYNOPSIS

    use Math::SegmentedEnvelope 'env';

    # Create random envelope
    my $e = env();

    # Create with explicit definition
    my $e = env(
        [
            [0, 1, 0.8, 0.7, 0],      # levels (N+1 values)
            [0.1, 0.2, 0.4, 0.3],     # durations (N values)
            [1, 2, 1, -3]             # curves (N values, negative = ease-out)
        ],
        is_morph => 1,
        is_fold_over => 1
    );

    # Evaluate at time t
    my $value = $e->at(0.5);

    # Get static evaluator (closure) for performance
    my $s = $e->static;
    my $value = $s->(0.5);

    # Generate lookup table
    my @table = $e->table(1024);

=head1 DESCRIPTION

Math::SegmentedEnvelope creates and evaluates segmented envelopes with curved
segments. Useful for audio synthesis, animation, or any application requiring
smooth interpolation between control points.

=head1 METHODS

=head2 new

    my $e = Math::SegmentedEnvelope->new(%options);
    my $e = Math::SegmentedEnvelope->new($def, %options);

Create a new envelope. If no definition is provided, a random envelope is generated.

Options:

=over 4

=item def

Array reference containing [levels, durations, curves].

=item is_morph

Apply smoothing function (default sine-based) to curve interpolation.

=item is_hold

Clamp time to [0, duration] range.

=item is_fold_over

Mirror/fold time when exceeding duration.

=item is_wrap_neg

Affect negative time wrapping behavior.

=item morpher

Custom morpher code reference. Default is sin(t * PI/2)^2.

=item border_level

Default border level for start/end of random envelopes. Scalar or [start, end] array.

=back

=head2 at($t)

Evaluate envelope at time $t. Returns the interpolated value.

=head2 static

Returns a static evaluator closure that captures the current envelope state.
More efficient for repeated evaluation as it avoids method call overhead.

    my $s = $e->static;
    my $value = $s->(0.5);

=head2 table($size, $loop, $from, $to)

Generate a lookup table. Returns list of $size values.

=head2 level($idx, [$value])

Get/set level at index.

=head2 levels([@values])

Get/set all levels.

=head2 dur($idx, [$value])

Get/set duration at index.

=head2 durs([@values])

Get/set all durations.

=head2 curve($idx, [$value])

Get/set curve at index.

=head2 curves([@values])

Get/set all curves.

=head2 duration

Returns total duration.

=head2 segments

Returns number of segments.

=head2 normalize_duration

Normalize durations to sum to 1.0.

=head2 clean

Reset internal cached state.

=head2 def

Returns the envelope definition as [levels, durations, curves].

=head2 scale($factor)

Returns a new envelope with all levels multiplied by $factor.

    my $louder = $e->scale(2.0);   # Double all levels
    my $quieter = $e->scale(0.5);  # Halve all levels

=head2 reverse

Returns a new envelope with reversed direction. The levels and durations are
reversed, and curve signs are flipped to maintain the same shape characteristics.

    my $reversed = $e->reverse;

=head2 delay($time)

Returns a new envelope with a delay (hold at initial level) prepended.

    my $delayed = $e->delay(0.5);  # 500ms delay before envelope starts

=head2 blend($other, $mix, %opts)

Returns a new envelope that blends this envelope with another.

    my $blended = $e1->blend($e2, 0.5);  # 50/50 mix

Parameters:

=over 4

=item * $other - The envelope to blend with

=item * $mix - Blend ratio, 0.0 = all self, 1.0 = all other (default: 0.5)

=back

Options:

=over 4

=item * segments - Number of segments in output envelope (default: 32)

=item * duration - Duration of output envelope (default: self's duration)

=back

Both envelopes are resampled and time-stretched to the output duration.

=head1 EXPORTED FUNCTIONS

=head2 env

Shortcut for Math::SegmentedEnvelope->new().

=head2 adsr($attack, $decay, $sustain, $release, %opts)

Create an ADSR (Attack-Decay-Sustain-Release) envelope.

    use Math::SegmentedEnvelope 'adsr';

    my $e = adsr(0.1, 0.2, 0.7, 0.5);  # A=0.1s, D=0.2s, S=70%, R=0.5s

Parameters:

=over 4

=item * $attack - Attack time (default: 0.1)

=item * $decay - Decay time (default: 0.1)

=item * $sustain - Sustain level as fraction of peak, 0-1 (default: 0.7)

=item * $release - Release time (default: 0.3)

=back

Options:

=over 4

=item * peak - Peak level (default: 1.0)

=item * sustain_time - Duration of sustain phase (default: 0.5)

=item * attack_curve - Curve for attack segment (default: 2)

=item * decay_curve - Curve for decay segment (default: -2)

=item * release_curve - Curve for release segment (default: -2)

=back

Also accepts standard envelope options (is_morph, is_hold, etc.).

=head2 perc($attack, $decay, %opts)

Create a percussive envelope (fast attack, exponential decay to zero).

    use Math::SegmentedEnvelope 'perc';

    my $e = perc(0.01, 0.3);  # 10ms attack, 300ms decay

Parameters:

=over 4

=item * $attack - Attack time (default: 0.01)

=item * $decay - Decay time (default: 0.5)

=back

Options:

=over 4

=item * peak - Peak level (default: 1.0)

=item * attack_curve - Curve for attack (default: 2)

=item * decay_curve - Curve for decay (default: -3)

=back

Also accepts standard envelope options (is_morph, is_hold, etc.).

=head2 asr($attack, $sustain_time, $release, %opts)

Create an ASR (Attack-Sustain-Release) envelope. Unlike ADSR, there is no decay
phase - the envelope goes directly to peak and holds there.

    use Math::SegmentedEnvelope 'asr';

    my $e = asr(0.1, 0.5, 0.3);  # A=0.1s, S=0.5s, R=0.3s

Parameters:

=over 4

=item * $attack - Attack time (default: 0.1)

=item * $sustain_time - Sustain duration at peak level (default: 0.5)

=item * $release - Release time (default: 0.3)

=back

Options:

=over 4

=item * peak - Peak/sustain level (default: 1.0)

=item * attack_curve - Curve for attack segment (default: 2)

=item * release_curve - Curve for release segment (default: -2)

=back

Also accepts standard envelope options (is_morph, is_hold, etc.).

=head2 concat(@envelopes)

Concatenate multiple envelopes into a single envelope.

    use Math::SegmentedEnvelope qw(perc asr concat);

    my $e1 = perc(0.01, 0.2);
    my $e2 = asr(0.1, 0.3, 0.2);
    my $combined = concat($e1, $e2);

The envelopes are joined end-to-end. The end level of each envelope becomes
the start level of the transition to the next envelope.

Also works as a class method:

    my $combined = Math::SegmentedEnvelope->concat($e1, $e2, $e3);

=head1 AUTHOR

Yegor Korablev E<lt>egor@cpan.orgE<gt>

=head1 LICENSE

This is free software; you can redistribute it and/or modify it under
the same terms as Perl itself.

=cut
