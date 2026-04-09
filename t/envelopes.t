use strict;
use warnings;
use Test::More tests => 87;
use Math::SegmentedEnvelope qw(adsr asr perc concat);

my $dev = 0.0001;

# Test ADSR envelope
{
    my $e = adsr(0.1, 0.1, 0.7, 0.3);

    ok($e, 'adsr creates envelope');
    is($e->segments, 4, 'adsr has 4 segments');
    ok(abs($e->duration - 1.0) < $dev, 'adsr duration is sum of A+D+S+R');

    # Check levels at key points
    ok(abs($e->at(0) - 0) < $dev, 'adsr starts at 0');
    ok(abs($e->at(0.1) - 1.0) < $dev, 'adsr reaches peak at attack');
    ok(abs($e->at(0.2) - 0.7) < $dev, 'adsr reaches sustain after decay');
    ok(abs($e->at(0.5) - 0.7) < $dev, 'adsr holds sustain level');
    ok(abs($e->at(1.0) - 0) < $dev, 'adsr ends at 0');
}

# Test ADSR with custom options
{
    my $e = adsr(0.2, 0.2, 0.5, 0.4, peak => 2.0, sustain_time => 0.2);

    is($e->segments, 4, 'custom adsr has 4 segments');
    ok(abs($e->duration - 1.0) < $dev, 'custom adsr duration');
    ok(abs($e->at(0.2) - 2.0) < $dev, 'custom adsr peak is 2.0');
    ok(abs($e->at(0.4) - 1.0) < $dev, 'custom adsr sustain is peak*0.5');
}

# Test ADSR as class method
{
    my $e = Math::SegmentedEnvelope->adsr(0.1, 0.1, 0.7, 0.3);
    ok($e, 'adsr works as class method');
    is($e->segments, 4, 'class method adsr has 4 segments');
}

# Test perc envelope
{
    my $e = perc(0.01, 0.5);

    ok($e, 'perc creates envelope');
    is($e->segments, 2, 'perc has 2 segments');
    ok(abs($e->duration - 0.51) < $dev, 'perc duration is attack + decay');

    # Check levels
    ok(abs($e->at(0) - 0) < $dev, 'perc starts at 0');
    ok(abs($e->at(0.01) - 1.0) < $dev, 'perc reaches peak');
    ok(abs($e->at(0.51) - 0) < $dev, 'perc ends at 0');
}

# Test perc with custom options
{
    my $e = perc(0.05, 0.2, peak => 0.8);

    ok(abs($e->at(0.05) - 0.8) < $dev, 'custom perc peak is 0.8');
    ok(abs($e->at(0.25) - 0) < $dev, 'custom perc ends at 0');
}

# Test perc as class method
{
    my $e = Math::SegmentedEnvelope->perc(0.02, 0.3);
    ok($e, 'perc works as class method');
    is($e->segments, 2, 'class method perc has 2 segments');
}

# Test ASR envelope
{
    my $e = asr(0.1, 0.5, 0.3);

    ok($e, 'asr creates envelope');
    is($e->segments, 3, 'asr has 3 segments');
    ok(abs($e->duration - 0.9) < $dev, 'asr duration is A+S+R');

    # Check levels at key points
    ok(abs($e->at(0) - 0) < $dev, 'asr starts at 0');
    ok(abs($e->at(0.1) - 1.0) < $dev, 'asr reaches peak at attack');
    ok(abs($e->at(0.3) - 1.0) < $dev, 'asr holds at peak during sustain');
    ok(abs($e->at(0.6) - 1.0) < $dev, 'asr still at peak end of sustain');
    ok(abs($e->at(0.9) - 0) < $dev, 'asr ends at 0');
}

# Test ASR with custom options
{
    my $e = asr(0.2, 0.3, 0.2, peak => 0.5);

    is($e->segments, 3, 'custom asr has 3 segments');
    ok(abs($e->at(0.2) - 0.5) < $dev, 'custom asr peak is 0.5');
    ok(abs($e->at(0.4) - 0.5) < $dev, 'custom asr sustain at peak');
}

# Test ASR as class method
{
    my $e = Math::SegmentedEnvelope->asr(0.1, 0.4, 0.2);
    ok($e, 'asr works as class method');
    is($e->segments, 3, 'class method asr has 3 segments');
}

# Test concat
{
    my $e1 = perc(0.1, 0.2);  # 0 -> 1 -> 0, duration 0.3
    my $e2 = perc(0.1, 0.2);  # 0 -> 1 -> 0, duration 0.3

    my $combined = concat($e1, $e2);

    ok($combined, 'concat creates envelope');
    is($combined->segments, 4, 'concat has sum of segments');
    ok(abs($combined->duration - 0.6) < $dev, 'concat duration is sum');

    # Check shape
    ok(abs($combined->at(0) - 0) < $dev, 'concat starts at 0');
    ok(abs($combined->at(0.1) - 1.0) < $dev, 'concat first peak');
    ok(abs($combined->at(0.3) - 0) < $dev, 'concat first end/second start');
    ok(abs($combined->at(0.4) - 1.0) < $dev, 'concat second peak');
    ok(abs($combined->at(0.6) - 0) < $dev, 'concat ends at 0');
}

# Test concat with different envelopes
{
    my $e1 = asr(0.1, 0.2, 0.1);  # 0 -> 1 -> 1 -> 0
    my $e2 = perc(0.05, 0.15);    # 0 -> 1 -> 0

    my $combined = concat($e1, $e2);

    is($combined->segments, 5, 'concat asr+perc has 5 segments');
    ok(abs($combined->duration - 0.6) < $dev, 'concat asr+perc duration');
}

# Test concat as class method
{
    my $e1 = perc(0.1, 0.1);
    my $e2 = perc(0.1, 0.1);
    my $combined = Math::SegmentedEnvelope->concat($e1, $e2);
    ok($combined, 'concat works as class method');
    is($combined->segments, 4, 'class method concat has correct segments');
}

# Test scale method
{
    my $e = perc(0.1, 0.2, peak => 1.0);

    my $scaled = $e->scale(2.0);
    ok($scaled, 'scale returns new envelope');
    is($scaled->segments, 2, 'scaled envelope has same segments');
    ok(abs($scaled->duration - $e->duration) < $dev, 'scale preserves duration');
    ok(abs($scaled->at(0.1) - 2.0) < $dev, 'scale doubles peak');
    ok(abs($scaled->at(0) - 0) < $dev, 'scale: zero stays zero');
    ok(abs($scaled->at(0.3) - 0) < $dev, 'scale: zero stays zero at end');

    # Original unchanged
    ok(abs($e->at(0.1) - 1.0) < $dev, 'original unchanged after scale');
}

# Test scale with fractional factor
{
    my $e = asr(0.1, 0.2, 0.1, peak => 1.0);
    my $half = $e->scale(0.5);

    ok(abs($half->at(0.1) - 0.5) < $dev, 'scale 0.5 halves peak');
    ok(abs($half->at(0.2) - 0.5) < $dev, 'scale 0.5 halves sustain');
}

# Test reverse method
{
    my $e = perc(0.1, 0.2);  # 0 -> 1 -> 0

    my $rev = $e->reverse;
    ok($rev, 'reverse returns new envelope');
    is($rev->segments, 2, 'reversed envelope has same segments');
    ok(abs($rev->duration - $e->duration) < $dev, 'reverse preserves duration');

    # Reversed perc: 0 -> 1 -> 0 becomes 0 -> 1 -> 0 (symmetric)
    # But durations are reversed: 0.2 attack, 0.1 decay
    ok(abs($rev->at(0) - 0) < $dev, 'reversed starts at 0');
    ok(abs($rev->at(0.2) - 1.0) < $dev, 'reversed peak at 0.2');
    ok(abs($rev->at(0.3) - 0) < $dev, 'reversed ends at 0');
}

# Test reverse with asymmetric envelope
{
    my $e = asr(0.1, 0.3, 0.2);  # 0 -> 1 -> 1 -> 0, total 0.6

    my $rev = $e->reverse;

    # Reversed: 0 -> 1 -> 1 -> 0 with durations [0.2, 0.3, 0.1]
    ok(abs($rev->at(0) - 0) < $dev, 'reversed asr starts at 0');
    ok(abs($rev->at(0.2) - 1.0) < $dev, 'reversed asr reaches peak');
    ok(abs($rev->at(0.5) - 1.0) < $dev, 'reversed asr holds');
    ok(abs($rev->at(0.6) - 0) < $dev, 'reversed asr ends at 0');
}

# Test delay method
{
    my $e = perc(0.1, 0.2);  # 0 -> 1 -> 0, duration 0.3

    my $delayed = $e->delay(0.5);
    ok($delayed, 'delay returns new envelope');
    is($delayed->segments, 3, 'delayed envelope has +1 segment');
    ok(abs($delayed->duration - 0.8) < $dev, 'delay adds to duration');

    # Check shape
    ok(abs($delayed->at(0) - 0) < $dev, 'delayed starts at 0');
    ok(abs($delayed->at(0.25) - 0) < $dev, 'delayed holds during delay');
    ok(abs($delayed->at(0.5) - 0) < $dev, 'delayed still at 0 at delay end');
    ok(abs($delayed->at(0.6) - 1.0) < $dev, 'delayed reaches peak');
    ok(abs($delayed->at(0.8) - 0) < $dev, 'delayed ends at 0');

    # Original unchanged
    ok(abs($e->duration - 0.3) < $dev, 'original unchanged after delay');
}

# Test delay with zero/negative time
{
    my $e = perc(0.1, 0.2);
    my $same = $e->delay(0);
    is($same, $e, 'delay(0) returns same envelope');

    my $neg = $e->delay(-1);
    is($neg, $e, 'delay(negative) returns same envelope');
}

# Test blend method
{
    # Create two simple envelopes
    my $e1 = Math::SegmentedEnvelope->new([[0, 1, 0], [0.5, 0.5], [1, 1]]);
    my $e2 = Math::SegmentedEnvelope->new([[1, 0, 1], [0.5, 0.5], [1, 1]]);

    my $blended = $e1->blend($e2, 0.5, segments => 10);
    ok($blended, 'blend returns new envelope');
    is($blended->segments, 10, 'blend creates specified segments');
    ok(abs($blended->duration - 1.0) < $dev, 'blend uses first envelope duration');

    # At mix=0.5, start should be (0+1)/2 = 0.5
    ok(abs($blended->at(0) - 0.5) < $dev, 'blend start is average');
}

# Test blend with different mix ratios
{
    my $e1 = Math::SegmentedEnvelope->new([[0, 1], [1], [1]]);
    my $e2 = Math::SegmentedEnvelope->new([[2, 2], [1], [1]]);

    # mix=0 should be all e1
    my $all_e1 = $e1->blend($e2, 0, segments => 4);
    ok(abs($all_e1->at(0) - 0) < $dev, 'blend mix=0 is all self at start');
    ok(abs($all_e1->at(1) - 1) < $dev, 'blend mix=0 is all self at end');

    # mix=1 should be all e2
    my $all_e2 = $e1->blend($e2, 1, segments => 4);
    ok(abs($all_e2->at(0) - 2) < $dev, 'blend mix=1 is all other at start');
    ok(abs($all_e2->at(1) - 2) < $dev, 'blend mix=1 is all other at end');
}
