# The P6opaque auto-vivification and atomics differential program (spec
# traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md, section 2).
#
# Drives get_attribute's auto-vivification in src/6model/reprs/P6opaque.c
# with fixed inputs: an unbound object attribute whose auto-viv value is a
# concrete object (a list, a hash, a P6opaque object with attributes of each
# kind: each read of an unbound slot binds a copy), a type object (bound as
# it is), absent (the read gives null), and an attribute bound to null; in a
# plain type and in a mixin type (whose hook arm reads through the replaced
# body); is_attribute_initialized before and after each; then the atomic
# attribute operations (casattr, atomicbindattr, atomicload and
# atomicstore through attribute references, atomicinc_i, atomicdec_i,
# atomicadd_i, cas_i) on one thread, and the same from four threads at once,
# of which only the final totals are printed; and the refusals of the
# interlude's X2 (an atomic object operation on a flattened attribute) and X8
# (an atomic integer operation on a big-integer or narrow attribute). Then
# loops of 100,000 iterations that read auto-vivifying attributes of fresh
# objects, compiled from text one copy per type so that the specialiser's
# P6opaque hook rewrites them (sp_getvc_o, sp_getvt_o and the sp_p6oget
# forms; the census of tools/bench/repr/spesh-census.py --ops=p6opaque lists
# what it did).
#
# Every output line is
#     <case name>: <result>
# and a caught exception prints
#     <case name>: DIED <message>
# Nothing in the output varies from run to run: no addresses, no object ids,
# no hash iteration order, no timings, and of the threaded cases only the
# totals. Each line prints the same with the specialiser and without it.
# tools/bench/repr/diff.sh --programs=p6opaque runs it on two builds and
# compares the output byte for byte; the record of what the C REPR prints is
# traces/llm/bench/po-base.md.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6opaque-autoviv.nqp

sub t($name, &code) {
    my $result;
    try { $result := code(); CATCH { $result := 'DIED ' ~ nqp::getmessage($!) } }
    say("$name: $result");
}

sub int_type(str $debug_name, int $bits) {
    my $type := nqp::newtype(nqp::null(), 'P6int');
    nqp::setdebugtypename($type, $debug_name);
    nqp::composetype($type, nqp::hash('integer', nqp::hash('bits', $bits)));
    $type
}
my $int64_type := int_type('int64_type', 64);
my $int32_type := int_type('int32_type', 32);
my $int8_type := int_type('int8_type', 8);
my $num_type := nqp::newtype(nqp::null(), 'P6num');
nqp::setdebugtypename($num_type, 'num_type');
nqp::composetype($num_type, nqp::hash('float', nqp::hash('bits', 64)));
my $str_type := nqp::newtype(nqp::null(), 'P6str');
nqp::setdebugtypename($str_type, 'str_type');
nqp::composetype($str_type, nqp::hash());
my $big_type := nqp::newtype(nqp::null(), 'P6bigint');
nqp::setdebugtypename($big_type, 'big_type');
nqp::composetype($big_type, nqp::hash());

sub new_opaque(str $debug_name, int $mixin) {
    my $type := $mixin ?? nqp::newmixintype(nqp::null(), 'P6opaque') !! nqp::newtype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($type, $debug_name);
    $type
}

# The value an auto-vivifying attribute copies: a P6opaque object with an
# object, an int, a num and a str attribute.
my $template_type := new_opaque('Template', 0);
nqp::composetype($template_type, nqp::hash('attribute', nqp::list(nqp::list($template_type, nqp::list(
    nqp::hash('name', '$!o'), nqp::hash('name', '$!i', 'type', $int64_type),
    nqp::hash('name', '$!n', 'type', $num_type), nqp::hash('name', '$!s', 'type', $str_type)), nqp::list()))));
my $template := nqp::create($template_type);
nqp::bindattr($template, $template_type, '$!o', nqp::list('shared'));
nqp::bindattr_i($template, $template_type, '$!i', 42);
nqp::bindattr_n($template, $template_type, '$!n', 2.5e0);
nqp::bindattr_s($template, $template_type, '$!s', 'template');
my $list_template := nqp::list(1, 2, 3);
my $hash_template := nqp::hash('k', 'v');
my $type_template := nqp::newtype(nqp::null(), 'VMArray');
nqp::setdebugtypename($type_template, 'TypeTemplate');
nqp::composetype($type_template, nqp::hash());

# The attributes: av_list, av_hash, av_object (concrete auto-viv values),
# av_type (a type object), plain (none), and an int, a str for
# is_attribute_initialized of flattened attributes. The same layout in a
# plain type and in a mixin type (an object of the plain type reblessed to
# it reads through its replaced body).
my $key := new_opaque('AutoKey', 0);
my @attributes := nqp::list(
    nqp::hash('name', '$!av_list', 'auto_viv_container', $list_template),
    nqp::hash('name', '$!av_hash', 'auto_viv_container', $hash_template),
    nqp::hash('name', '$!av_object', 'auto_viv_container', $template),
    nqp::hash('name', '$!av_type', 'auto_viv_container', $type_template),
    nqp::hash('name', '$!plain'),
    nqp::hash('name', '$!int', 'type', $int64_type),
    nqp::hash('name', '$!str', 'type', $str_type));
my $auto := new_opaque('Auto', 0);
nqp::composetype($auto, nqp::hash('attribute', nqp::list(nqp::list($key, @attributes, nqp::list()))));
my $auto_mixin := new_opaque('AutoMixin', 1);
my $mixin_key := new_opaque('AutoMixinKey', 0);
nqp::composetype($auto_mixin, nqp::hash('attribute', nqp::list(
    nqp::list($mixin_key, nqp::list(nqp::hash('name', '$!extra', 'type', $int64_type), nqp::hash('name', '$!extra_obj')), nqp::list($key)),
    nqp::list($key, @attributes, nqp::list()))));
# A type with no auto-viv value at all (repr_data->auto_viv_values is null).
my $bare := new_opaque('Bare', 0);
nqp::composetype($bare, nqp::hash('attribute', nqp::list(nqp::list($bare, nqp::list(nqp::hash('name', '$!o')), nqp::list()))));

# The elements of a list of ints and strs, as text.
sub join_list(@list) {
    my @parts := nqp::list_s();
    for @list -> $element { nqp::push_s(@parts, ~$element) }
    nqp::join(',', @parts)
}
sub describe($value) {
    if nqp::isnull($value) { '<null>' }
    elsif !nqp::isconcrete($value) { 'type ' ~ nqp::reprname($value) }
    elsif nqp::islist($value) { 'list ' ~ join_list($value) }
    elsif nqp::ishash($value) { 'hash k=' ~ $value<k> ~ ' elems ' ~ nqp::elems($value) }
    elsif nqp::eqaddr(nqp::what($value), $template_type) {
        'template o=' ~ join_list(nqp::getattr($value, $template_type, '$!o')) ~ ' i=' ~ nqp::getattr_i($value, $template_type, '$!i')
            ~ ' n=' ~ nqp::getattr_n($value, $template_type, '$!n') ~ ' s=' ~ nqp::getattr_s($value, $template_type, '$!s')
    }
    else { 'object ' ~ nqp::reprname($value) }
}
my @names := nqp::list_s('$!av_list', '$!av_hash', '$!av_object', '$!av_type', '$!plain', '$!int', '$!str');
sub inited($object) {
    my @parts := nqp::list_s();
    for @names -> $name { nqp::push_s(@parts, nqp::substr($name, 2) ~ '=' ~ nqp::attrinited($object, $key, $name)) }
    nqp::join(' ', @parts)
}

for nqp::list(nqp::list('plain', 0), nqp::list('mixin', 1)) -> @variant {
    my str $variant := @variant[0];
    my $object := nqp::create($auto);
    nqp::rebless($object, $auto_mixin) if @variant[1];
    t("$variant.inited.fresh", { inited($object) });
    for nqp::list_s('$!av_list', '$!av_hash', '$!av_object', '$!av_type', '$!plain') -> $name {
        my str $short := nqp::substr($name, 2);
        t("$variant.read.$short", { describe(nqp::getattr($object, $key, $name)) });
    }
    t("$variant.inited.after.reads", { inited($object) });
    # The copies are copies: changing one changes neither the template nor
    # the next object's copy.
    t("$variant.copy.is.copy", {
        nqp::push(nqp::getattr($object, $key, '$!av_list'), 4);
        nqp::bindkey(nqp::getattr($object, $key, '$!av_hash'), 'k', 'changed');
        nqp::bindattr_i(nqp::getattr($object, $key, '$!av_object'), $template_type, '$!i', -1);
        my $next := nqp::create($auto);
        describe(nqp::getattr($object, $key, '$!av_list')) ~ '; ' ~ describe(nqp::getattr($object, $key, '$!av_hash'))
            ~ '; ' ~ describe(nqp::getattr($object, $key, '$!av_object')) ~ '; next ' ~ describe(nqp::getattr($next, $key, '$!av_list'))
            ~ '; ' ~ describe(nqp::getattr($next, $key, '$!av_object')) ~ '; template ' ~ describe($list_template) ~ '; ' ~ describe($template)
    });
    # A shared attribute of the copied object is shared (copy_to is shallow).
    t("$variant.copy.shallow", {
        my $next := nqp::create($auto);
        nqp::eqaddr(nqp::getattr(nqp::getattr($next, $key, '$!av_object'), $template_type, '$!o'),
            nqp::getattr($template, $template_type, '$!o')) ?? 'shares $!o' !! 'copies $!o'
    });
    # Bound to null (VMNull is an object): the slot is initialized and reads
    # as null; it does not vivify again.
    t("$variant.bind.null", {
        nqp::bindattr($object, $key, '$!av_list', nqp::null());
        my str $before := nqp::attrinited($object, $key, '$!av_list');
        "inited $before then " ~ describe(nqp::getattr($object, $key, '$!av_list')) ~ ' inited ' ~ nqp::attrinited($object, $key, '$!av_list')
    });
    t("$variant.bind.then.read", {
        nqp::bindattr($object, $key, '$!plain', nqp::list('bound'));
        nqp::bindattr_s($object, $key, '$!str', 'now bound');
        describe(nqp::getattr($object, $key, '$!plain')) ~ ' ' ~ inited($object)
    });
    t("$variant.str.bound.null", {
        nqp::bindattr_s($object, $key, '$!str', nqp::null_s());
        'inited ' ~ nqp::attrinited($object, $key, '$!str')
    });
    t("$variant.clone", { my $copy := nqp::clone($object); inited($copy) ~ ' ' ~ describe(nqp::getattr($copy, $key, '$!av_object')) });
    t("$variant.collections", { nqp::force_gc(); describe(nqp::getattr($object, $key, '$!av_object')) ~ ' ' ~ describe(nqp::getattr($object, $key, '$!plain')) });
}
t('mixin.extra', {
    my $object := nqp::create($auto_mixin);
    nqp::bindattr_i($object, $mixin_key, '$!extra', 9);
    nqp::getattr_i($object, $mixin_key, '$!extra') ~ ' ' ~ describe(nqp::getattr($object, $mixin_key, '$!extra_obj')) ~ ' ' ~ describe(nqp::getattr($object, $key, '$!av_list'))
});
t('bare.read', { describe(nqp::getattr(nqp::create($bare), $bare, '$!o')) });
t('bare.inited', { nqp::attrinited(nqp::create($bare), $bare, '$!o') });
t('inited.unknown', { nqp::attrinited(nqp::create($auto), $key, '$!nonesuch') });
t('inited.wrong.key', { nqp::attrinited(nqp::create($auto), $auto, '$!plain') });

# nqp classes: NQPMu is the auto-viv value of each `$!` attribute (a type
# object, bound as it is); `@!` and `%!` attributes have none (nqp
# vivifies them in the compiler).
class Classy {
    has $!scalar;
    has @!array;
    has %!hash;
    has int $!int;
    has str $!str;
}
t('nqp.inited.fresh', {
    my $object := nqp::create(Classy);
    nqp::attrinited($object, Classy, '$!scalar') ~ nqp::attrinited($object, Classy, '@!array') ~ nqp::attrinited($object, Classy, '%!hash')
        ~ nqp::attrinited($object, Classy, '$!int') ~ nqp::attrinited($object, Classy, '$!str')
});
t('nqp.getattr.fresh', {
    my $object := nqp::create(Classy);
    describe(nqp::getattr($object, Classy, '$!scalar')) ~ ' ' ~ describe(nqp::getattr($object, Classy, '@!array')) ~ ' ' ~ describe(nqp::getattr($object, Classy, '%!hash'))
});

# ------------------------------------------------------------- the atomics

# An int attribute reference type registered for nqp, as Rakudo does.
class RefHOW { }
my $int_attr_ref := nqp::newtype(RefHOW, 'NativeRef');
nqp::composetype($int_attr_ref, nqp::hash('nativeref', nqp::hash('type', int, 'refkind', 'attribute')));
nqp::sethllconfig('nqp', nqp::hash('int_attr_ref', $int_attr_ref));
class BigStore is repr('P6bigint') { }
my $atomic := new_opaque('Atomic', 0);
nqp::composetype($atomic, nqp::hash('attribute', nqp::list(nqp::list($atomic, nqp::list(
    nqp::hash('name', '$!object'), nqp::hash('name', '$!counter', 'type', $int64_type),
    nqp::hash('name', '$!narrow', 'type', $int32_type), nqp::hash('name', '$!tiny', 'type', $int8_type),
    nqp::hash('name', '$!before', 'type', $int8_type), nqp::hash('name', '$!after', 'type', $int8_type),
    nqp::hash('name', '$!num', 'type', $num_type), nqp::hash('name', '$!str', 'type', $str_type),
    nqp::hash('name', '$!big', 'type', BigStore)), nqp::list()))));
my $cell := nqp::create($atomic);
nqp::bindattr_i($cell, $atomic, '$!before', 7);
nqp::bindattr_i($cell, $atomic, '$!after', 9);
nqp::bindattr_s($cell, $atomic, '$!str', 'kept');
sub neighbours() {
    'before=' ~ nqp::getattr_i($cell, $atomic, '$!before') ~ ' tiny=' ~ nqp::getattr_i($cell, $atomic, '$!tiny')
        ~ ' after=' ~ nqp::getattr_i($cell, $atomic, '$!after') ~ ' str=' ~ nqp::getattr_s($cell, $atomic, '$!str')
        ~ ' big=' ~ nqp::tostr_I(nqp::getattr($cell, $atomic, '$!big'))
}
my $first := nqp::list('first');
my $second := nqp::list('second');
# casattr on the unbound slot: the slot holds no object, which the expected
# null (VMNull) is not, so nothing is stored; the old value is the empty
# slot's, which C returns as a C NULL in an object register (a finding of
# traces/llm/bench/po-base.md: passing it to a routine crashes the
# specialiser's logger), so it is only tested with isnull, in place.
t('atomic.casattr.empty', {
    my $witness := nqp::casattr($cell, $atomic, '$!object', nqp::null(), $first);
    (nqp::isnull($witness) ?? '<null>' !! 'not null') ~ ' now ' ~ describe(nqp::getattr($cell, $atomic, '$!object'))
});
t('atomic.bindattr.first', { nqp::atomicbindattr($cell, $atomic, '$!object', $first); describe(nqp::getattr($cell, $atomic, '$!object')) });
t('atomic.casattr.mismatch', { describe(nqp::casattr($cell, $atomic, '$!object', $second, $second)) ~ ' now ' ~ describe(nqp::getattr($cell, $atomic, '$!object')) });
t('atomic.casattr.match', { describe(nqp::casattr($cell, $atomic, '$!object', $first, $second)) ~ ' now ' ~ describe(nqp::getattr($cell, $atomic, '$!object')) });
t('atomic.bindattr', { nqp::atomicbindattr($cell, $atomic, '$!object', $first); describe(nqp::getattr($cell, $atomic, '$!object')) });
t('atomic.int.ops', {
    my $ref := nqp::getattrref_i($cell, $atomic, '$!counter');
    my @parts := nqp::list_s();
    nqp::push_s(@parts, 'inc ' ~ nqp::atomicinc_i($ref));
    nqp::push_s(@parts, 'inc ' ~ nqp::atomicinc_i($ref));
    nqp::push_s(@parts, 'dec ' ~ nqp::atomicdec_i($ref));
    nqp::push_s(@parts, 'add ' ~ nqp::atomicadd_i($ref, 100));
    nqp::push_s(@parts, 'cas.miss ' ~ nqp::cas_i($ref, 5, 1000));
    nqp::push_s(@parts, 'cas.hit ' ~ nqp::cas_i($ref, 101, -5));
    nqp::push_s(@parts, 'load ' ~ nqp::atomicload_i($ref));
    nqp::atomicstore_i($ref, 9223372036854775807);
    nqp::push_s(@parts, 'store.load ' ~ nqp::atomicload_i($ref));
    nqp::push_s(@parts, 'wrap ' ~ nqp::atomicinc_i($ref) ~ ' ' ~ nqp::getattr_i($cell, $atomic, '$!counter'));
    nqp::bindattr_i($cell, $atomic, '$!counter', 0);
    nqp::join(' ', @parts)
});
# The interlude's refusals: X2 (atomicbindattr and casattr over a flattened
# attribute's bytes) and X8 (an atomic integer operation through a
# reference to a big-integer, a 32-bit or an 8-bit attribute).
t('atomic.bindattr.int8', { nqp::atomicbindattr($cell, $atomic, '$!tiny', nqp::list(1)); 'stored' });
t('atomic.casattr.int8', { nqp::casattr($cell, $atomic, '$!tiny', nqp::null(), nqp::list(1)); 'stored' });
t('atomic.bindattr.str', { nqp::atomicbindattr($cell, $atomic, '$!str', nqp::list(1)); 'stored' });
t('atomic.bindattr.num', { nqp::atomicbindattr($cell, $atomic, '$!num', nqp::list(1)); 'stored' });
t('atomic.bindattr.big', { nqp::atomicbindattr($cell, $atomic, '$!big', nqp::list(1)); 'stored' });
t('atomic.inc.big', { nqp::atomicinc_i(nqp::getattrref_i($cell, $atomic, '$!big')) });
t('atomic.inc.int32', { nqp::atomicinc_i(nqp::getattrref_i($cell, $atomic, '$!narrow')) });
t('atomic.inc.int8', { nqp::atomicinc_i(nqp::getattrref_i($cell, $atomic, '$!tiny')) });
t('atomic.cas.big', { nqp::cas_i(nqp::getattrref_i($cell, $atomic, '$!big'), 0, 1) });
t('atomic.load.big', { nqp::atomicload_i(nqp::getattrref_i($cell, $atomic, '$!big')) });
t('atomic.unknown', { nqp::casattr($cell, $atomic, '$!nonesuch', nqp::null(), $first) });
t('atomic.unknown.int', { nqp::atomicinc_i(nqp::getattrref_i($cell, $atomic, '$!nonesuch')) });
t('atomic.neighbours', { neighbours() });

# Four threads at once, each 25,000 times: atomicinc_i, a cas_i loop that
# adds 3, and a casattr loop that replaces the list in $!object by one with
# one more element. Only the totals are printed. Each compare-and-swap loop
# has one read and one swap, retried by not counting the round: with a
# separate retry read inside an inner loop, what the specialiser made of
# that read depended on whether the threads had collided before it was
# specialised (the census line of the casattr body's retry getattr_o was
# sp_get_o in some runs and an unrewritten getattr_o in others;
# traces/llm/bench/po-base.md, section 3).
my int $per_thread := 25000;
sub run_threads(&body) {
    my @threads := nqp::list();
    my int $thread_number := 0;
    while $thread_number < 4 { nqp::push(@threads, nqp::newthread(&body, 0)); $thread_number++ }
    for @threads -> $thread { nqp::threadrun($thread) }
    for @threads -> $thread { nqp::threadjoin($thread) }
}
t('threads.atomicinc', {
    my $ref := nqp::getattrref_i($cell, $atomic, '$!counter');
    run_threads(sub () { my int $index := 0; while $index < $per_thread { nqp::atomicinc_i($ref); $index++ } });
    'total ' ~ nqp::getattr_i($cell, $atomic, '$!counter')
});
t('threads.cas_i', {
    my $ref := nqp::getattrref_i($cell, $atomic, '$!counter');
    nqp::bindattr_i($cell, $atomic, '$!counter', 0);
    run_threads(sub () {
        my int $index := 0;
        while $index < $per_thread {
            my int $seen := nqp::atomicload_i($ref);
            $index++ if nqp::cas_i($ref, $seen, $seen + 3) == $seen;
        }
    });
    'total ' ~ nqp::getattr_i($cell, $atomic, '$!counter')
});
t('threads.casattr', {
    nqp::bindattr($cell, $atomic, '$!object', nqp::list_i(0));
    run_threads(sub () {
        my int $index := 0;
        while $index < $per_thread {
            my $seen := nqp::getattr($cell, $atomic, '$!object');
            my $next := nqp::list_i(nqp::atpos_i($seen, 0) + 1);
            $index++ if nqp::eqaddr(nqp::casattr($cell, $atomic, '$!object', $seen, $next), $seen);
        }
    });
    'total ' ~ nqp::atpos_i(nqp::getattr($cell, $atomic, '$!object'), 0)
});
t('threads.neighbours', { neighbours() });

# ---------------------------------------------------------------- the loops

# Each loop reads auto-vivifying attributes of a fresh object per
# iteration (made by the caller, so that the reading routine sees an
# object it did not make), compiled from text per type so that each routine
# sees one type. census_<variant>_get reads the four auto-viv attributes
# and the plain one through the key; the result is a checksum.
my $compiler := nqp::getcomp('nqp');
sub named_source(str $source, str $census_name) { nqp::join($census_name, nqp::split('CENSUSNAME', $source)) }
my str $loop_source := '
sub census_CENSUSNAME_get_list($o, $k) { nqp::getattr($o, $k, \'$!av_list\') }
sub census_CENSUSNAME_get_hash($o, $k) { nqp::getattr($o, $k, \'$!av_hash\') }
sub census_CENSUSNAME_get_object($o, $k) { nqp::getattr($o, $k, \'$!av_object\') }
sub census_CENSUSNAME_get_type($o, $k) { nqp::getattr($o, $k, \'$!av_type\') }
sub census_CENSUSNAME_get_plain($o, $k) { nqp::getattr($o, $k, \'$!plain\') }
sub census_CENSUSNAME_make($type, $mixin) { my $o := nqp::create($type); nqp::rebless($o, $mixin) unless nqp::isnull($mixin); $o }
sub census_CENSUSNAME_loop($type, $mixin, $k, $t, int $count) {
    my int $sum := 0; my int $index := 0;
    while $index < $count {
        my $o := census_CENSUSNAME_make($type, $mixin);
        my $list := census_CENSUSNAME_get_list($o, $k);
        nqp::push($list, $index) if nqp::bitand_i($index, 1);
        $sum := $sum + nqp::elems(census_CENSUSNAME_get_list($o, $k)) * 3
            + nqp::elems(census_CENSUSNAME_get_hash($o, $k))
            + nqp::getattr_i(census_CENSUSNAME_get_object($o, $k), $t, \'$!i\')
            + nqp::isconcrete(census_CENSUSNAME_get_type($o, $k)) * 1000
            + nqp::isnull(census_CENSUSNAME_get_plain($o, $k)) * 7;
        $index++;
    }
    "sum=$sum"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
for nqp::list(nqp::list('plain', $auto, nqp::null()), nqp::list('mixin', $auto_mixin, nqp::null()),
        nqp::list('reblessed', $auto, $auto_mixin)) -> @loop_case {
    t('loop.' ~ @loop_case[0], {
        $compiler.eval(named_source($loop_source, 'autoviv_' ~ @loop_case[0]));
        my &loop := nqp::gethllsym('nqp', 'p6opaque_loop');
        loop(@loop_case[1], nqp::atpos(@loop_case, 2), $key, $template_type, 100000)
    });
}
# nqp classes in a loop: the compiler's hints, NQPMu vivified.
sub classy_scalar($object) { nqp::getattr($object, Classy, '$!scalar') }
sub classy_loop() {
    my int $sum := 0; my int $index := 0;
    while $index < 100000 {
        my $object := nqp::create(Classy);
        $sum := $sum + nqp::eqaddr(classy_scalar($object), NQPMu) + 2 * nqp::isnull(classy_scalar($object));
        $index++;
    }
    "sum=$sum"
}
t('loop.nqp.class', { classy_loop() });

say('done: p6opaque-autoviv');
