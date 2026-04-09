use strict;
use warnings;
use ExtUtils::MakeMaker;

WriteMakefile(
    NAME             => 'Math::SegmentedEnvelope',
    VERSION_FROM     => 'lib/Math/SegmentedEnvelope.pm',
    ABSTRACT_FROM    => 'lib/Math/SegmentedEnvelope.pm',
    AUTHOR           => 'Yegor Korablev <egor@cpan.org>',
    LICENSE          => 'perl_5',
    MIN_PERL_VERSION => '5.010',
    PREREQ_PM        => {},
    CONFIGURE_REQUIRES => {
        'ExtUtils::MakeMaker' => '0',
    },
    TEST_REQUIRES => {
        'Test::More' => '0',
    },
    XS               => { 'SegmentedEnvelope.xs' => 'SegmentedEnvelope.c' },
    OBJECT           => 'SegmentedEnvelope$(OBJ_EXT)',
    LIBS             => [''],
    DEFINE           => '',
    INC              => '-I.',
    clean            => { FILES => 'Math-SegmentedEnvelope-* SegmentedEnvelope.c' },
);
