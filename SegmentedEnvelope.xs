#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

typedef struct {
    double *levels;      /* N+1 level values */
    double *durations;   /* N duration values */
    double *curves;      /* N curve values */
    int segments;        /* N (number of segments) */
    double total_duration;

    /* Flags */
    int is_morph;
    int is_hold;
    int is_fold_over;
    int is_wrap_neg;

    /* Custom morpher (NULL = use default sine) */
    SV *morpher_cv;

    /* Border levels for random generation */
    double border_start;
    double border_end;

    /* Cached state for sequential access optimization */
    int current_segment;
    int past_segment;
    double passed_duration;
    double level_diff;
    int is_neg;
    int is_asc;
} SegmentedEnvelope;

/* Default morpher: sin(t * PI/2)^2 */
static double default_morpher(double t) {
    double s = sin(t * M_PI / 2.0);
    return s * s;
}

/* Call Perl morpher callback */
static double call_morpher(pTHX_ SV *morpher_cv, double t) {
    dSP;
    int count;
    double result;

    ENTER;
    SAVETMPS;

    PUSHMARK(SP);
    XPUSHs(sv_2mortal(newSVnv(t)));
    PUTBACK;

    count = call_sv(morpher_cv, G_SCALAR);

    SPAGAIN;

    if (count != 1)
        croak("Morpher callback did not return a single value");

    result = POPn;

    PUTBACK;
    FREETMPS;
    LEAVE;

    return result;
}

/* Apply morphing to a value */
static double wrap_value(pTHX_ SegmentedEnvelope *env, double t) {
    if (!env->is_morph)
        return t;
    if (env->morpher_cv && SvOK(env->morpher_cv))
        return call_morpher(aTHX_ env->morpher_cv, t);
    return default_morpher(t);
}

/* Wrap position based on hold/fold/wrap settings */
static double wrap_pos(SegmentedEnvelope *env, double t) {
    double total = env->total_duration;
    double at;
    int fold_check;

    if (env->is_hold) {
        if (t > 0)
            return (t > total) ? total : t;
        return 0;
    }

    at = fabs(t);
    if (at > total) {
        fold_check = (int)(at / total) % 2;
        if (t < 0 && env->is_wrap_neg)
            fold_check = !fold_check;

        if (env->is_fold_over && fold_check) {
            /* fold */
            return (1.0 - (at / total - floor(at / total))) * total;
        } else {
            /* wrap */
            return (at / total - floor(at / total)) * total;
        }
    }
    return at;
}

/* Update cached segment data */
static void update_current_segment(SegmentedEnvelope *env, int i) {
    env->current_segment = i;
    env->level_diff = env->levels[i + 1] - env->levels[i];
    env->is_neg = (env->curves[i] < 0) ? 1 : 0;
    env->is_asc = (env->level_diff < 0 || env->is_neg) ? -1 : 1;
    env->past_segment = i;
}

/* Main evaluation function */
static double envelope_at(pTHX_ SegmentedEnvelope *env, double t) {
    double pd, d;
    int i;
    double val, curve_abs, ratio;

    t = wrap_pos(env, t);
    pd = env->passed_duration;
    i = env->current_segment;

    /* backward search */
    while (t < pd && i > 0) {
        pd -= env->durations[--i];
    }

    /* remove duration of passed segments */
    if (i == 0)
        pd = 0;
    else
        t -= pd;

    /* forward search - determine segment */
    while (i < env->segments) {
        d = env->durations[i];
        if (t > d && i != env->segments - 1) {
            t -= d;
            pd += d;
            i++;
        } else {
            if (t > d)
                t = d;
            if (i != env->past_segment)
                update_current_segment(env, i);
            break;
        }
    }

    /* cache state for next call */
    if (pd != env->passed_duration)
        env->passed_duration = pd;
    if (i != env->current_segment)
        env->current_segment = i;

    /* calculate result */
    d = env->durations[i];
    ratio = (env->is_neg ? (d - t) : t) / d;
    val = wrap_value(aTHX_ env, fabs(ratio));
    curve_abs = fabs(env->curves[i]);
    val = pow(val, curve_abs) * env->is_asc + env->is_neg;
    val = fabs(val) * env->level_diff + env->levels[i];

    return val;
}

/* Normalize array sum to 1.0 */
static void normalize_sum(double *arr, int len) {
    double sum = 0;
    int i;
    for (i = 0; i < len; i++)
        sum += arr[i];
    if (sum > 0) {
        for (i = 0; i < len; i++)
            arr[i] /= sum;
    }
}

/* Calculate total duration */
static double calc_total_duration(double *durations, int segments) {
    double total = 0;
    int i;
    for (i = 0; i < segments; i++)
        total += durations[i];
    return total;
}

/* Free envelope memory */
static void free_envelope(pTHX_ SegmentedEnvelope *env) {
    if (env) {
        if (env->levels) Safefree(env->levels);
        if (env->durations) Safefree(env->durations);
        if (env->curves) Safefree(env->curves);
        if (env->morpher_cv) SvREFCNT_dec(env->morpher_cv);
        Safefree(env);
    }
}

/* Generate random envelope */
static void generate_random_envelope(pTHX_ SegmentedEnvelope *env) {
    int size = (int)(rand() / (double)RAND_MAX * 5) + 3;
    int i;
    double *norm_durs;

    env->segments = size;

    Newx(env->levels, size + 1, double);
    Newx(env->durations, size, double);
    Newx(env->curves, size, double);

    /* levels: border_start, random values, border_end */
    env->levels[0] = env->border_start;
    for (i = 1; i < size; i++)
        env->levels[i] = (double)rand() / RAND_MAX;
    env->levels[size] = env->border_end;

    /* durations: random, then normalize */
    Newx(norm_durs, size, double);
    for (i = 0; i < size; i++)
        norm_durs[i] = (double)rand() / RAND_MAX + 0.2;
    normalize_sum(norm_durs, size);
    for (i = 0; i < size; i++)
        env->durations[i] = norm_durs[i];
    Safefree(norm_durs);

    /* curves: random between -3 and 3 (excluding -1 to 1) */
    for (i = 0; i < size; i++) {
        double c = (double)rand() / RAND_MAX * 2 + 1;  /* 1 to 3 */
        if (rand() % 2)
            c = -c;
        env->curves[i] = c;
    }

    env->total_duration = calc_total_duration(env->durations, env->segments);
}

/* Structure for static closure */
typedef struct {
    double *levels;
    double *durations;
    double *curves;
    int segments;
    double total_duration;
    int is_morph;
    int is_hold;
    int is_fold_over;
    int is_wrap_neg;
    SV *morpher_cv;

    /* Mutable state for the closure */
    int current_segment;
    int past_segment;
    double passed_duration;
    double level_diff;
    int is_neg;
    int is_asc;
} StaticEnvelope;

/* Evaluate static envelope */
static double static_at(pTHX_ StaticEnvelope *env, double t) {
    double pd, d, at;
    int i;
    double val, curve_abs, ratio;
    int fold_check;

    /* wrap_pos inline */
    if (env->is_hold) {
        if (t > 0)
            t = (t > env->total_duration) ? env->total_duration : t;
        else
            t = 0;
    } else {
        at = fabs(t);
        if (at > env->total_duration) {
            fold_check = (int)(at / env->total_duration) % 2;
            if (t < 0 && env->is_wrap_neg)
                fold_check = !fold_check;

            if (env->is_fold_over && fold_check) {
                t = (1.0 - (at / env->total_duration - floor(at / env->total_duration))) * env->total_duration;
            } else {
                t = (at / env->total_duration - floor(at / env->total_duration)) * env->total_duration;
            }
        } else {
            t = at;
        }
    }

    pd = env->passed_duration;
    i = env->current_segment;

    /* backward */
    while (t < pd && i > 0)
        pd -= env->durations[--i];

    if (i == 0)
        pd = 0;
    else
        t -= pd;

    /* forward */
    while (i < env->segments) {
        d = env->durations[i];
        if (t > d && i != env->segments - 1) {
            t -= d;
            pd += d;
            i++;
        } else {
            if (t > d)
                t = d;
            if (i != env->past_segment) {
                env->current_segment = i;
                env->level_diff = env->levels[i + 1] - env->levels[i];
                env->is_neg = (env->curves[i] < 0) ? 1 : 0;
                env->is_asc = (env->level_diff < 0 || env->is_neg) ? -1 : 1;
                env->past_segment = i;
            }
            break;
        }
    }

    env->passed_duration = pd;
    env->current_segment = i;

    /* calculate result */
    d = env->durations[i];
    ratio = (env->is_neg ? (d - t) : t) / d;

    /* wrap_value inline */
    if (env->is_morph) {
        if (env->morpher_cv && SvOK(env->morpher_cv))
            val = call_morpher(aTHX_ env->morpher_cv, fabs(ratio));
        else
            val = default_morpher(fabs(ratio));
    } else {
        val = fabs(ratio);
    }

    curve_abs = fabs(env->curves[i]);
    val = pow(val, curve_abs) * env->is_asc + env->is_neg;
    val = fabs(val) * env->level_diff + env->levels[i];

    return val;
}

/* Free static envelope */
static void free_static_envelope(pTHX_ StaticEnvelope *env) {
    if (env) {
        if (env->levels) Safefree(env->levels);
        if (env->durations) Safefree(env->durations);
        if (env->curves) Safefree(env->curves);
        if (env->morpher_cv) SvREFCNT_dec(env->morpher_cv);
        Safefree(env);
    }
}

MODULE = Math::SegmentedEnvelope    PACKAGE = Math::SegmentedEnvelope

PROTOTYPES: DISABLE

SV *
new(class, ...)
    SV *class
PREINIT:
    SegmentedEnvelope *env;
    SV *def_sv = NULL;
    AV *def_av;
    AV *levels_av, *durs_av, *curves_av;
    int i, num_levels, num_durs, num_curves;
    HV *stash;
    SV *self;
    const char *classname;
CODE:
    /* Allocate and initialize */
    Newxz(env, 1, SegmentedEnvelope);
    env->border_start = (double)rand() / RAND_MAX;
    env->border_end = (double)rand() / RAND_MAX;
    env->morpher_cv = NULL;
    env->current_segment = 0;
    env->past_segment = -1;
    env->passed_duration = 0;

    /* Parse arguments */
    if (items > 1) {
        int arg_start = 1;

        /* Check if first arg is a def array or hash key */
        if (SvROK(ST(1)) && SvTYPE(SvRV(ST(1))) == SVt_PVAV) {
            def_sv = ST(1);
            arg_start = 2;
        } else if (items >= 3 && SvPOK(ST(1))) {
            STRLEN len;
            const char *key = SvPV(ST(1), len);
            if (strEQ(key, "def") && SvROK(ST(2)) && SvTYPE(SvRV(ST(2))) == SVt_PVAV) {
                def_sv = ST(2);
                arg_start = 3;
            }
        }

        /* Parse remaining key-value pairs */
        for (i = arg_start; i < items; i += 2) {
            if (i + 1 < items && SvPOK(ST(i))) {
                STRLEN len;
                const char *key = SvPV(ST(i), len);
                SV *val = ST(i + 1);

                if (strEQ(key, "def") && SvROK(val) && SvTYPE(SvRV(val)) == SVt_PVAV) {
                    def_sv = val;
                } else if (strEQ(key, "is_morph")) {
                    env->is_morph = SvTRUE(val) ? 1 : 0;
                } else if (strEQ(key, "is_hold")) {
                    env->is_hold = SvTRUE(val) ? 1 : 0;
                } else if (strEQ(key, "is_fold_over")) {
                    env->is_fold_over = SvTRUE(val) ? 1 : 0;
                } else if (strEQ(key, "is_wrap_neg")) {
                    env->is_wrap_neg = SvTRUE(val) ? 1 : 0;
                } else if (strEQ(key, "morpher")) {
                    if (SvROK(val) && SvTYPE(SvRV(val)) == SVt_PVCV) {
                        env->morpher_cv = newSVsv(val);
                    }
                } else if (strEQ(key, "border_level")) {
                    if (SvROK(val) && SvTYPE(SvRV(val)) == SVt_PVAV) {
                        AV *bl = (AV*)SvRV(val);
                        if (av_len(bl) >= 0)
                            env->border_start = SvNV(*av_fetch(bl, 0, 0));
                        if (av_len(bl) >= 1)
                            env->border_end = SvNV(*av_fetch(bl, 1, 0));
                        else
                            env->border_end = env->border_start;
                    } else {
                        env->border_start = SvNV(val);
                        env->border_end = env->border_start;
                    }
                }
            }
        }
    }

    /* Initialize envelope data */
    if (def_sv) {
        def_av = (AV*)SvRV(def_sv);
        if (av_len(def_av) != 2)
            croak("def must have exactly 3 elements");

        levels_av = (AV*)SvRV(*av_fetch(def_av, 0, 0));
        durs_av = (AV*)SvRV(*av_fetch(def_av, 1, 0));
        curves_av = (AV*)SvRV(*av_fetch(def_av, 2, 0));

        num_levels = av_len(levels_av) + 1;
        num_durs = av_len(durs_av) + 1;
        num_curves = av_len(curves_av) + 1;

        if (num_levels != num_durs + 1 || num_levels != num_curves + 1 || num_durs != num_curves)
            croak("size mismatch in envelope definition");

        env->segments = num_durs;
        Newx(env->levels, num_levels, double);
        Newx(env->durations, num_durs, double);
        Newx(env->curves, num_curves, double);

        for (i = 0; i < num_levels; i++)
            env->levels[i] = SvNV(*av_fetch(levels_av, i, 0));
        for (i = 0; i < num_durs; i++)
            env->durations[i] = SvNV(*av_fetch(durs_av, i, 0));
        for (i = 0; i < num_curves; i++)
            env->curves[i] = SvNV(*av_fetch(curves_av, i, 0));

        env->total_duration = calc_total_duration(env->durations, env->segments);
    } else {
        /* Generate random envelope */
        generate_random_envelope(aTHX_ env);
    }

    /* Create blessed reference */
    classname = SvPOK(class) ? SvPV_nolen(class) : "Math::SegmentedEnvelope";
    self = newSViv(PTR2IV(env));
    self = newRV_noinc(self);
    stash = gv_stashpv(classname, GV_ADD);
    sv_bless(self, stash);

    RETVAL = self;
OUTPUT:
    RETVAL

void
DESTROY(self)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    if (sv_isobject(self) && SvROK(self)) {
        env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
        free_envelope(aTHX_ env);
    }

double
at(self, t)
    SV *self
    double t
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    RETVAL = envelope_at(aTHX_ env, t);
OUTPUT:
    RETVAL

SV *
static(self)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
    StaticEnvelope *senv;
    SV *closure;
    CV *cv;
    int i;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));

    /* Create a copy of the envelope data for the closure */
    Newxz(senv, 1, StaticEnvelope);
    senv->segments = env->segments;
    senv->total_duration = env->total_duration;
    senv->is_morph = env->is_morph;
    senv->is_hold = env->is_hold;
    senv->is_fold_over = env->is_fold_over;
    senv->is_wrap_neg = env->is_wrap_neg;
    senv->current_segment = 0;
    senv->past_segment = -1;
    senv->passed_duration = 0;

    Newx(senv->levels, env->segments + 1, double);
    Newx(senv->durations, env->segments, double);
    Newx(senv->curves, env->segments, double);

    for (i = 0; i <= env->segments; i++)
        senv->levels[i] = env->levels[i];
    for (i = 0; i < env->segments; i++) {
        senv->durations[i] = env->durations[i];
        senv->curves[i] = env->curves[i];
    }

    if (env->morpher_cv && SvOK(env->morpher_cv))
        senv->morpher_cv = newSVsv(env->morpher_cv);
    else
        senv->morpher_cv = NULL;

    /* Create blessed reference that holds the static envelope pointer */
    closure = newSViv(PTR2IV(senv));
    RETVAL = sv_bless(newRV_noinc(closure),
                      gv_stashpv("Math::SegmentedEnvelope::Static", GV_ADD));
OUTPUT:
    RETVAL

void
table(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
    StaticEnvelope senv;
    int size = 1024;
    int loop = 1;
    double from = 0;
    double to;
    int i;
    double range, lp, p;
    AV *result;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));

    if (items > 1) size = SvIV(ST(1));
    if (items > 2) loop = SvIV(ST(2));
    if (items > 3) from = SvNV(ST(3));
    to = (items > 4) ? SvNV(ST(4)) : env->total_duration;

    if (size <= 0)
        croak("table size should be >= 1");

    /* Initialize local static envelope */
    senv.segments = env->segments;
    senv.total_duration = env->total_duration;
    senv.is_morph = env->is_morph;
    senv.is_hold = env->is_hold;
    senv.is_fold_over = env->is_fold_over;
    senv.is_wrap_neg = env->is_wrap_neg;
    senv.levels = env->levels;
    senv.durations = env->durations;
    senv.curves = env->curves;
    senv.morpher_cv = env->morpher_cv;
    senv.current_segment = 0;
    senv.past_segment = -1;
    senv.passed_duration = 0;
    senv.level_diff = 0;
    senv.is_neg = 0;
    senv.is_asc = 0;

    range = to - from;
    lp = (double)loop / size;

    SP -= items;
    EXTEND(SP, size);
    for (i = 0; i < size; i++) {
        p = i * lp;
        p = p - floor(p);
        PUSHs(sv_2mortal(newSVnv(static_at(aTHX_ &senv, from + range * p))));
    }
    XSRETURN(size);

void
clean(self)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    env->total_duration = calc_total_duration(env->durations, env->segments);
    env->current_segment = 0;
    env->past_segment = -1;
    env->passed_duration = 0;

double
duration(self)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    RETVAL = env->total_duration;
OUTPUT:
    RETVAL

int
segments(self)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    RETVAL = env->segments;
OUTPUT:
    RETVAL

SV *
level(self, idx, ...)
    SV *self
    int idx
PREINIT:
    SegmentedEnvelope *env;
    int real_idx;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    real_idx = (idx >= 0) ? idx : (env->segments + 1 + idx);

    if (real_idx < 0 || real_idx > env->segments)
        croak("no such index '%d' in definition part '0'", idx);

    if (items > 2) {
        env->levels[real_idx] = SvNV(ST(2));
        if (abs(env->current_segment - real_idx) <= 1)
            update_current_segment(env, env->current_segment);
    }

    RETVAL = newSVnv(env->levels[real_idx]);
OUTPUT:
    RETVAL

void
levels(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
    int i;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));

    if (items > 1) {
        if (items - 1 != env->segments + 1)
            croak("size mismatch against initial definition");
        for (i = 0; i <= env->segments; i++)
            env->levels[i] = SvNV(ST(i + 1));
        update_current_segment(env, env->current_segment);
    }

    SP -= items;
    EXTEND(SP, env->segments + 1);
    for (i = 0; i <= env->segments; i++)
        PUSHs(sv_2mortal(newSVnv(env->levels[i])));
    XSRETURN(env->segments + 1);

SV *
dur(self, idx, ...)
    SV *self
    int idx
PREINIT:
    SegmentedEnvelope *env;
    int real_idx;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    real_idx = (idx >= 0) ? idx : (env->segments + idx);

    if (real_idx < 0 || real_idx >= env->segments)
        croak("no such index '%d' in definition part '1'", idx);

    if (items > 2) {
        env->durations[real_idx] = SvNV(ST(2));
        env->total_duration = calc_total_duration(env->durations, env->segments);
        env->current_segment = 0;
        env->past_segment = -1;
        env->passed_duration = 0;
    }

    RETVAL = newSVnv(env->durations[real_idx]);
OUTPUT:
    RETVAL

void
durs(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
    int i;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));

    if (items > 1) {
        if (items - 1 != env->segments)
            croak("size mismatch against initial definition");
        for (i = 0; i < env->segments; i++)
            env->durations[i] = SvNV(ST(i + 1));
        env->total_duration = calc_total_duration(env->durations, env->segments);
        env->current_segment = 0;
        env->past_segment = -1;
        env->passed_duration = 0;
    }

    SP -= items;
    EXTEND(SP, env->segments);
    for (i = 0; i < env->segments; i++)
        PUSHs(sv_2mortal(newSVnv(env->durations[i])));
    XSRETURN(env->segments);

SV *
curve(self, idx, ...)
    SV *self
    int idx
PREINIT:
    SegmentedEnvelope *env;
    int real_idx;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    real_idx = (idx >= 0) ? idx : (env->segments + idx);

    if (real_idx < 0 || real_idx >= env->segments)
        croak("no such index '%d' in definition part '2'", idx);

    if (items > 2) {
        env->curves[real_idx] = SvNV(ST(2));
        if (env->current_segment == real_idx)
            update_current_segment(env, env->current_segment);
    }

    RETVAL = newSVnv(env->curves[real_idx]);
OUTPUT:
    RETVAL

void
curves(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
    int i;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));

    if (items > 1) {
        if (items - 1 != env->segments)
            croak("size mismatch against initial definition");
        for (i = 0; i < env->segments; i++)
            env->curves[i] = SvNV(ST(i + 1));
        update_current_segment(env, env->current_segment);
    }

    SP -= items;
    EXTEND(SP, env->segments);
    for (i = 0; i < env->segments; i++)
        PUSHs(sv_2mortal(newSVnv(env->curves[i])));
    XSRETURN(env->segments);

SV *
is_morph(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    if (items > 1)
        env->is_morph = SvTRUE(ST(1)) ? 1 : 0;
    RETVAL = env->is_morph ? &PL_sv_yes : &PL_sv_no;
OUTPUT:
    RETVAL

SV *
is_hold(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    if (items > 1)
        env->is_hold = SvTRUE(ST(1)) ? 1 : 0;
    RETVAL = env->is_hold ? &PL_sv_yes : &PL_sv_no;
OUTPUT:
    RETVAL

SV *
is_fold_over(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    if (items > 1)
        env->is_fold_over = SvTRUE(ST(1)) ? 1 : 0;
    RETVAL = env->is_fold_over ? &PL_sv_yes : &PL_sv_no;
OUTPUT:
    RETVAL

SV *
is_wrap_neg(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    if (items > 1)
        env->is_wrap_neg = SvTRUE(ST(1)) ? 1 : 0;
    RETVAL = env->is_wrap_neg ? &PL_sv_yes : &PL_sv_no;
OUTPUT:
    RETVAL

SV *
morpher(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    if (items > 1) {
        if (env->morpher_cv) {
            SvREFCNT_dec(env->morpher_cv);
            env->morpher_cv = NULL;
        }
        if (SvOK(ST(1)) && SvROK(ST(1)) && SvTYPE(SvRV(ST(1))) == SVt_PVCV) {
            env->morpher_cv = newSVsv(ST(1));
        }
    }
    if (env->morpher_cv && SvOK(env->morpher_cv))
        RETVAL = newSVsv(env->morpher_cv);
    else
        RETVAL = &PL_sv_undef;
OUTPUT:
    RETVAL

SV *
border_level(self, ...)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
    AV *result;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    if (items > 1) {
        SV *val = ST(1);
        if (SvROK(val) && SvTYPE(SvRV(val)) == SVt_PVAV) {
            AV *bl = (AV*)SvRV(val);
            if (av_len(bl) >= 0)
                env->border_start = SvNV(*av_fetch(bl, 0, 0));
            if (av_len(bl) >= 1)
                env->border_end = SvNV(*av_fetch(bl, 1, 0));
            else
                env->border_end = env->border_start;
        } else {
            env->border_start = SvNV(val);
            env->border_end = env->border_start;
        }
    }
    result = newAV();
    av_push(result, newSVnv(env->border_start));
    av_push(result, newSVnv(env->border_end));
    RETVAL = newRV_noinc((SV*)result);
OUTPUT:
    RETVAL

SV *
normalize_duration(self)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));
    normalize_sum(env->durations, env->segments);
    env->total_duration = calc_total_duration(env->durations, env->segments);
    env->current_segment = 0;
    env->past_segment = -1;
    env->passed_duration = 0;
    RETVAL = newSVsv(self);
OUTPUT:
    RETVAL

SV *
def(self)
    SV *self
PREINIT:
    SegmentedEnvelope *env;
    AV *result, *levels_av, *durs_av, *curves_av;
    int i;
CODE:
    env = INT2PTR(SegmentedEnvelope*, SvIV(SvRV(self)));

    levels_av = newAV();
    durs_av = newAV();
    curves_av = newAV();

    for (i = 0; i <= env->segments; i++)
        av_push(levels_av, newSVnv(env->levels[i]));
    for (i = 0; i < env->segments; i++) {
        av_push(durs_av, newSVnv(env->durations[i]));
        av_push(curves_av, newSVnv(env->curves[i]));
    }

    result = newAV();
    av_push(result, newRV_noinc((SV*)levels_av));
    av_push(result, newRV_noinc((SV*)durs_av));
    av_push(result, newRV_noinc((SV*)curves_av));

    RETVAL = newRV_noinc((SV*)result);
OUTPUT:
    RETVAL

MODULE = Math::SegmentedEnvelope    PACKAGE = Math::SegmentedEnvelope::Static

void
DESTROY(self)
    SV *self
PREINIT:
    StaticEnvelope *senv;
CODE:
    if (sv_isobject(self) && SvROK(self)) {
        senv = INT2PTR(StaticEnvelope*, SvIV(SvRV(self)));
        free_static_envelope(aTHX_ senv);
    }

double
call(self, t)
    SV *self
    double t
PREINIT:
    StaticEnvelope *senv;
CODE:
    senv = INT2PTR(StaticEnvelope*, SvIV(SvRV(self)));
    RETVAL = static_at(aTHX_ senv, t);
OUTPUT:
    RETVAL
