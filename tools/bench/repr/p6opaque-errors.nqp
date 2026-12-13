# The P6opaque error differential program (spec
# traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md, section 2).
#
# Reaches every MVM_exception_throw_adhoc of src/6model/reprs/P6opaque.c
# that a program can reach, and prints its message: allocate of a type that
# was never composed; the attribute lookups (no such attribute, through each
# function that looks one up), the wrong kind of access, a box of another
# type or a type object bound into a flattened attribute (X6), the atomic
# refusals (X2, X8); the box functions without a box target; compose (a type
# composed twice, no protocol, too many classes, a missing or unusable
# attribute name, two box targets of a kind, two delegates of a kind or a
# flattened one, too many attributes, an object too large); serialization of
# a type that was never composed; the reader of a row (a written row whose
# REPR data is replaced, in the blob, by one that no compose makes: every
# check of deserialize_stable_size and deserialize_repr_data that such a row
# reaches); change_type (rebless) and its layout checks; the delegates; the
# attribute offsets that a container spec and a dispatcher ask for. The
# record traces/llm/bench/po-base.md lists the sites, which case reaches
# each, and why the others cannot be reached. A site that another
# P6opaque program reaches as well is reached here too.
#
# Every output line is
#     <case name>: <result>
# and a caught exception prints
#     <case name>: DIED <message>
# Nothing in the output varies from run to run. Each line prints the same
# with the specialiser and without it. tools/bench/repr/diff.sh
# --programs=p6opaque runs it on two builds and compares the output byte for
# byte.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6opaque-errors.nqp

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
my $uint_type := nqp::newtype(nqp::null(), 'P6int');
nqp::setdebugtypename($uint_type, 'uint_type');
nqp::composetype($uint_type, nqp::hash('integer', nqp::hash('bits', 64, 'unsigned', 1)));
my $num_type := nqp::newtype(nqp::null(), 'P6num');
nqp::setdebugtypename($num_type, 'num_type');
nqp::composetype($num_type, nqp::hash('float', nqp::hash('bits', 64)));
my $num32_type := nqp::newtype(nqp::null(), 'P6num');
nqp::setdebugtypename($num32_type, 'num32_type');
nqp::composetype($num32_type, nqp::hash('float', nqp::hash('bits', 32)));
my $str_type := nqp::newtype(nqp::null(), 'P6str');
nqp::setdebugtypename($str_type, 'str_type');
nqp::composetype($str_type, nqp::hash());
my $big_type := nqp::newtype(nqp::null(), 'P6bigint');
nqp::setdebugtypename($big_type, 'big_type');
nqp::composetype($big_type, nqp::hash());

sub new_opaque(str $debug_name) {
    my $type := nqp::newtype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($type, $debug_name);
    $type
}
sub new_mixin(str $debug_name) {
    my $type := nqp::newmixintype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($type, $debug_name);
    $type
}
# A type composed from one class with the attribute hashes given.
sub one_class($type, @attributes) {
    nqp::composetype($type, nqp::hash('attribute', nqp::list(nqp::list($type, @attributes, nqp::list()))));
    $type
}

# A class with an object, an int64, an int32, a num, a str and a big
# integer attribute, and no box target.
my $plain := one_class(new_opaque('Plain'), nqp::list(
    nqp::hash('name', '$!obj'), nqp::hash('name', '$!int', 'type', $int64_type),
    nqp::hash('name', '$!narrow', 'type', $int32_type), nqp::hash('name', '$!num', 'type', $num_type),
    nqp::hash('name', '$!str', 'type', $str_type), nqp::hash('name', '$!big', 'type', $big_type)));
my $object := nqp::create($plain);

# ------------------------------------------------------------ allocate

t('allocate.uncomposed', { nqp::create(new_opaque('Uncomposed')); 'created' });
t('allocate.uncomposed.mixin', { nqp::create(new_mixin('UncomposedMixin')); 'created' });

# -------------------------------------------------- attribute functions

# no_such_attribute through each caller.
t('lookup.get', { nqp::getattr($object, $plain, '$!nonesuch') });
t('lookup.get_i', { nqp::getattr_i($object, $plain, '$!nonesuch') });
t('lookup.bind', { nqp::bindattr($object, $plain, '$!nonesuch', nqp::null()); 'bound' });
t('lookup.bind_s', { nqp::bindattr_s($object, $plain, '$!nonesuch', 'x'); 'bound' });
t('lookup.inited', { nqp::attrinited($object, $plain, '$!nonesuch') });
t('lookup.atomic', { nqp::atomicbindattr($object, $plain, '$!nonesuch', nqp::null()); 'bound' });
t('lookup.wrong.handle', { nqp::getattr($object, $int64_type, '$!obj') });
t('lookup.hint', { nqp::hintfor($plain, '$!nonesuch') });
# invalid_access_kind: a native access to an object attribute.
t('kind.get_i', { nqp::getattr_i($object, $plain, '$!obj') });
t('kind.get_u', { nqp::getattr_u($object, $plain, '$!obj') });
t('kind.get_n', { nqp::getattr_n($object, $plain, '$!obj') });
t('kind.get_s', { nqp::getattr_s($object, $plain, '$!obj') });
t('kind.bind_i', { nqp::bindattr_i($object, $plain, '$!obj', 1); 'bound' });
t('kind.bind_u', { my uint $value := 1; nqp::bindattr_u($object, $plain, '$!obj', $value); 'bound' });
t('kind.bind_n', { nqp::bindattr_n($object, $plain, '$!obj', 1e0); 'bound' });
t('kind.bind_s', { nqp::bindattr_s($object, $plain, '$!obj', 'x'); 'bound' });
# X6: a type object into a flattened attribute; a box of another REPR.
t('flattened.typeobject.int', { nqp::bindattr($object, $plain, '$!int', $int64_type); 'bound' });
t('flattened.typeobject.num', { nqp::bindattr($object, $plain, '$!num', $num_type); 'bound' });
t('flattened.typeobject.str', { nqp::bindattr($object, $plain, '$!str', $str_type); 'bound' });
t('flattened.typeobject.big', { nqp::bindattr($object, $plain, '$!big', $big_type); 'bound' });
t('flattened.mismatch.num.into.int', { nqp::bindattr($object, $plain, '$!int', nqp::box_n(1e0, $num_type)); 'bound' });
t('flattened.mismatch.int32.into.int', { nqp::bindattr($object, $plain, '$!int', nqp::box_i(1, $int32_type)); 'bound' });
t('flattened.mismatch.list.into.str', { nqp::bindattr($object, $plain, '$!str', nqp::list()); 'bound' });
# The atomic refusals (X2, X8) and an int attribute reference type.
class RefHOW { }
my $int_attr_ref := nqp::newtype(RefHOW, 'NativeRef');
nqp::composetype($int_attr_ref, nqp::hash('nativeref', nqp::hash('type', int, 'refkind', 'attribute')));
nqp::sethllconfig('nqp', nqp::hash('int_attr_ref', $int_attr_ref));
t('atomic.object.into.int', { nqp::atomicbindattr($object, $plain, '$!int', nqp::list()); 'bound' });
t('atomic.cas.into.str', { nqp::casattr($object, $plain, '$!str', nqp::null(), nqp::list()); 'swapped' });
t('atomic.int.of.int32', { nqp::atomicinc_i(nqp::getattrref_i($object, $plain, '$!narrow')) });
t('atomic.int.of.big', { nqp::atomicinc_i(nqp::getattrref_i($object, $plain, '$!big')) });
t('atomic.int.of.object', { nqp::atomicinc_i(nqp::getattrref_i($object, $plain, '$!obj')) });

# ------------------------------------------------------------ the boxes

t('box.set_int', { nqp::box_i(1, $plain) });
t('box.get_int', { nqp::unbox_i($object) });
t('box.set_num', { nqp::box_n(1e0, $plain) });
t('box.get_num', { nqp::unbox_n($object) });
t('box.set_str', { nqp::box_s('x', $plain) });
t('box.get_str', { nqp::unbox_s($object) });
t('box.set_uint', { my uint $value := 1; nqp::box_u($value, $plain) });
t('box.get_uint', { nqp::unbox_u($object) });
t('box.boxed_ref', { nqp::tostr_I($object) });
t('box.boxed_ref.bool', { nqp::bool_I($object) });

# ------------------------------------------------------------- compose

t('compose.twice', { nqp::composetype($plain, nqp::hash('attribute', nqp::list())); 'composed' });
t('compose.no.protocol', { nqp::composetype(new_opaque('NoProtocol'), nqp::hash()); 'composed' });
t('compose.too.many.classes', {
    my $type := new_opaque('ManyClasses');
    my @classes := nqp::list();
    my $key := new_opaque('ManyClassesKey');
    my int $index := 0;
    while $index < 65536 { nqp::push(@classes, nqp::list($key, nqp::list(), nqp::list())); $index++ }
    nqp::composetype($type, nqp::hash('attribute', @classes));
    'composed'
});
t('compose.no.name', { one_class(new_opaque('NoName'), nqp::list(nqp::hash('type', $int64_type))); 'composed' });
t('compose.name.typeobject', { one_class(new_opaque('NameTypeObject'), nqp::list(nqp::hash('name', $str_type))); 'composed' });
t('compose.name.null.str.box', { one_class(new_opaque('NameNullBox'), nqp::list(nqp::hash('name', nqp::box_s(nqp::null_s(), $str_type)))); 'composed' });
t('compose.duplicate.int.box', {
    one_class(new_opaque('TwoIntBoxes'), nqp::list(nqp::hash('name', '$!a', 'type', $int64_type, 'box_target', 1),
        nqp::hash('name', '$!b', 'type', $big_type, 'box_target', 1)));
    'composed'
});
t('compose.duplicate.uint.box', {
    one_class(new_opaque('TwoUintBoxes'), nqp::list(nqp::hash('name', '$!a', 'type', $uint_type, 'box_target', 1),
        nqp::hash('name', '$!b', 'type', $uint_type, 'box_target', 1)));
    'composed'
});
t('compose.duplicate.num.box', {
    one_class(new_opaque('TwoNumBoxes'), nqp::list(nqp::hash('name', '$!a', 'type', $num_type, 'box_target', 1),
        nqp::hash('name', '$!b', 'type', $num32_type, 'box_target', 1)));
    'composed'
});
t('compose.duplicate.str.box', {
    one_class(new_opaque('TwoStrBoxes'), nqp::list(nqp::hash('name', '$!a', 'type', $str_type, 'box_target', 1),
        nqp::hash('name', '$!b', 'type', $str_type, 'box_target', 1)));
    'composed'
});
t('compose.duplicate.positional', {
    one_class(new_opaque('TwoPositional'), nqp::list(nqp::hash('name', '$!a', 'positional_delegate', 1),
        nqp::hash('name', '$!b', 'positional_delegate', 1)));
    'composed'
});
t('compose.flattened.positional', {
    one_class(new_opaque('FlatPositional'), nqp::list(nqp::hash('name', '$!a', 'type', $int64_type, 'positional_delegate', 1)));
    'composed'
});
t('compose.duplicate.associative', {
    one_class(new_opaque('TwoAssociative'), nqp::list(nqp::hash('name', '$!a', 'associative_delegate', 1),
        nqp::hash('name', '$!b', 'associative_delegate', 1)));
    'composed'
});
t('compose.flattened.associative', {
    one_class(new_opaque('FlatAssociative'), nqp::list(nqp::hash('name', '$!a', 'type', $str_type, 'associative_delegate', 1)));
    'composed'
});
sub many_attributes(int $count) {
    my @attributes := nqp::list();
    my int $index := 0;
    while $index < $count { nqp::push(@attributes, nqp::hash('name', '$!a' ~ $index)); $index++ }
    @attributes
}
t('compose.too.many.attributes', { one_class(new_opaque('ManyAttributes'), many_attributes(32769)); 'composed' });
t('compose.too.large', { one_class(new_opaque('TooLarge'), many_attributes(8200)); 'composed' });
t('compose.largest', { my $type := one_class(new_opaque('Largest'), many_attributes(8187)); nqp::isconcrete(nqp::create($type)) ?? 'created' !! 'not created' });
# After the refusals the types can still be composed (the refusal left no
# REPR data behind).
t('compose.after.refusal', {
    my $type := new_opaque('AfterRefusal');
    try { one_class($type, nqp::list(nqp::hash('name', '$!a', 'positional_delegate', 1), nqp::hash('name', '$!b', 'positional_delegate', 1))); CATCH { } }
    one_class($type, nqp::list(nqp::hash('name', '$!a')));
    my $made := nqp::create($type);
    nqp::bindattr($made, $type, '$!a', nqp::list(1));
    nqp::elems(nqp::getattr($made, $type, '$!a'))
});

# --------------------------------------------------------- change_type

my $base_key := new_opaque('BaseKey');
my $extra_key := new_opaque('ExtraKey');
my $other_key := new_opaque('OtherKey');
my $base := new_opaque('Base');
nqp::composetype($base, nqp::hash('attribute', nqp::list(nqp::list($base_key, nqp::list(
    nqp::hash('name', '$!a'), nqp::hash('name', '$!b', 'type', $int64_type)), nqp::list()))));
sub mixin_of(str $debug_name, @base_attributes) {
    my $mixin := new_mixin($debug_name);
    nqp::composetype($mixin, nqp::hash('attribute', nqp::list(
        nqp::list($extra_key, nqp::list(nqp::hash('name', '$!extra')), nqp::list($base_key)),
        nqp::list($base_key, @base_attributes, nqp::list()))));
    $mixin
}
my $good_mixin := mixin_of('GoodMixin', nqp::list(nqp::hash('name', '$!a'), nqp::hash('name', '$!b', 'type', $int64_type)));
t('rebless.good', { my $made := nqp::create($base); nqp::bindattr_i($made, $base_key, '$!b', 7); nqp::rebless($made, $good_mixin); nqp::getattr_i($made, $base_key, '$!b') });
t('rebless.typeobject', { nqp::rebless($base, $good_mixin); 'reblessed' });
t('rebless.other.repr', { nqp::rebless(nqp::create($base), nqp::newtype(nqp::null(), 'VMArray')); 'reblessed' });
t('rebless.not.mixin', { nqp::rebless(nqp::create($base), $plain); 'reblessed' });
t('rebless.uncomposed.mixin', { nqp::rebless(nqp::create($base), new_mixin('UncomposedTarget')); 'reblessed' });
t('rebless.other.mro', {
    my $mixin := new_mixin('OtherMro');
    nqp::composetype($mixin, nqp::hash('attribute', nqp::list(nqp::list($other_key, nqp::list(nqp::hash('name', '$!a')), nqp::list()))));
    nqp::rebless(nqp::create($base), $mixin);
    'reblessed'
});
t('rebless.fewer.attributes', { nqp::rebless(nqp::create($base), mixin_of('FewerAttributes', nqp::list(nqp::hash('name', '$!a')))); 'reblessed' });
t('rebless.renamed', { nqp::rebless(nqp::create($base), mixin_of('Renamed', nqp::list(nqp::hash('name', '$!a'), nqp::hash('name', '$!c', 'type', $int64_type)))); 'reblessed' });
t('rebless.retyped', { nqp::rebless(nqp::create($base), mixin_of('Retyped', nqp::list(nqp::hash('name', '$!a'), nqp::hash('name', '$!b', 'type', $num_type)))); 'reblessed' });
t('rebless.unflattened', { nqp::rebless(nqp::create($base), mixin_of('Unflattened', nqp::list(nqp::hash('name', '$!a'), nqp::hash('name', '$!b')))); 'reblessed' });
t('rebless.swapped', { nqp::rebless(nqp::create($base), mixin_of('Swapped', nqp::list(nqp::hash('name', '$!b', 'type', $int64_type), nqp::hash('name', '$!a')))); 'reblessed' });

# ----------------------------------------------------------- delegates

t('delegate.none.positional', { nqp::atpos($object, 0) });
t('delegate.none.bindpos', { nqp::bindpos($object, 0, nqp::null()); 'bound' });
t('delegate.none.push', { nqp::push($object, 1); 'pushed' });
t('delegate.none.pop', { nqp::pop($object) });
t('delegate.none.unshift', { nqp::unshift($object, 1); 'unshifted' });
t('delegate.none.shift', { nqp::shift($object) });
t('delegate.none.setelems', { nqp::setelems($object, 1); 'set' });
t('delegate.none.splice', { nqp::splice($object, nqp::list(), 0, 0); 'spliced' });
t('delegate.none.slice', { nqp::slice($object, 0, 0) });
t('delegate.none.associative', { nqp::atkey($object, 'k') });
t('delegate.none.bindkey', { nqp::bindkey($object, 'k', nqp::null()); 'bound' });
t('delegate.none.existskey', { nqp::existskey($object, 'k') });
t('delegate.none.deletekey', { nqp::deletekey($object, 'k'); 'deleted' });
t('delegate.none.elems', { nqp::elems($object) });
my $positional := one_class(new_opaque('Positional'), nqp::list(nqp::hash('name', '$!list', 'positional_delegate', 1)));
t('delegate.slice', { my $made := nqp::create($positional); nqp::bindattr($made, $positional, '$!list', nqp::list(1, 2)); nqp::slice($made, 0, 1) });

# ----------------------------------------------------- attribute offsets

# A container spec asks for the offset of its attributes in attrs_class.
sub container_store($container, $value) { }
sub container_spec(str $value_attribute, $attrs_class) {
    nqp::hash('store', &container_store, 'store_unchecked', &container_store, 'cas', &container_store,
        'atomic_store', &container_store, 'attrs_class', $attrs_class, 'value_attr', $value_attribute, 'descriptor_attr', '$!descriptor')
}
my $container_attrs := one_class(new_opaque('ContainerAttrs'), nqp::list(nqp::hash('name', '$!value'), nqp::hash('name', '$!descriptor')));
# The offset is asked of the type the spec is set on: one of another
# REPR, one never composed.
t('offset.other.repr', {
    my $array_type := nqp::newtype(nqp::null(), 'VMArray');
    nqp::setdebugtypename($array_type, 'ArrayContainer');
    nqp::setcontspec($array_type, 'value_desc_cont', container_spec('$!value', $container_attrs));
    'set'
});
t('offset.uncomposed', { nqp::setcontspec(new_opaque('UncomposedContainer'), 'value_desc_cont', container_spec('$!value', $container_attrs)); 'set' });
t('offset.other.handle', { nqp::setcontspec(one_class(new_opaque('Container1'), nqp::list(nqp::hash('name', '$!value'))), 'value_desc_cont', container_spec('$!value', nqp::newtype(nqp::null(), 'VMArray'))); 'set' });
t('offset.no.such.attribute', { nqp::setcontspec(one_class(new_opaque('Container2'), nqp::list(nqp::hash('name', '$!value'))), 'value_desc_cont', container_spec('$!nonesuch', $container_attrs)); 'set' });
# A dispatcher that tracks an attribute asks for its offset and kind.
my str $tracked_name := '';
nqp::register('p6opaque-errors-track', -> $capture {
    my $tracked := nqp::track('attr', nqp::track('arg', $capture, 0), $plain, $tracked_name);
    nqp::delegate('boot-value', nqp::syscall('dispatcher-insert-arg', nqp::syscall('dispatcher-drop-arg', $capture, 0), 0, $tracked));
});
for nqp::list_s('$!int', '$!narrow', '$!num', '$!str', '$!obj', '$!big', '$!nonesuch') -> $name {
    t('track.' ~ nqp::substr($name, 2), {
        $tracked_name := $name;
        # A new routine per attribute (a dispatch site records once).
        my $made := nqp::create($plain);
        nqp::bindattr_i($made, $plain, '$!int', 42);
        nqp::bindattr_n($made, $plain, '$!num', 2.5e0);
        nqp::bindattr_s($made, $plain, '$!str', 'tracked');
        nqp::bindattr($made, $plain, '$!obj', nqp::list(1, 2));
        nqp::getcomp('nqp').eval('sub one_site($made) { nqp::dispatch("p6opaque-errors-track", $made) }; nqp::bindhllsym("nqp", "p6opaque_track", &one_site)');
        my $result := nqp::gethllsym('nqp', 'p6opaque_track')($made);
        nqp::islist($result) ?? 'list of ' ~ nqp::elems($result) !! ~$result
    });
}

# --------------------------------------------------------- serialization

my $byte_type := nqp::newtype(nqp::null(), 'P6int');
nqp::composetype($byte_type, nqp::hash('integer', nqp::hash('bits', 8, 'unsigned', 1)));
my $bytes_type := nqp::newtype(nqp::null(), 'VMArray');
nqp::composetype($bytes_type, nqp::hash('array', nqp::hash('type', $byte_type)));
my @kept_contexts := nqp::list();
my int $context_number := 0;
# Serializes @objects in a context of their own; the blob and its string heap.
sub serialize(@objects) {
    my $context := nqp::createsc('P6OPAQUE_ERRORS_' ~ $context_number++);
    nqp::push(@kept_contexts, $context);
    my int $index := 0;
    for @objects -> $one { nqp::scsetobj($context, $index, $one); nqp::setobjsc($one, $context); $index++ }
    my @string_heap := nqp::list_s();
    my $blob := nqp::serializetobuf($context, @string_heap, $bytes_type);
    nqp::list($blob, @string_heap)
}
t('serialize.uncomposed', { serialize(nqp::list(new_opaque('UncomposedSerialized'))); 'serialized' });

my str $base64_digits := 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
sub bytes_to_base64($bytes) {
    my @parts := nqp::list_s();
    my int $byte_count := nqp::elems($bytes);
    my int $index := 0;
    while $index < $byte_count {
        my int $bytes_left := $byte_count - $index;
        my int $triple := nqp::atpos_i($bytes, $index) * 65536;
        $triple := $triple + nqp::atpos_i($bytes, $index + 1) * 256 if $bytes_left > 1;
        $triple := $triple + nqp::atpos_i($bytes, $index + 2) if $bytes_left > 2;
        nqp::push_s(@parts, nqp::substr($base64_digits, nqp::bitand_i(nqp::bitshiftr_i($triple, 18), 63), 1));
        nqp::push_s(@parts, nqp::substr($base64_digits, nqp::bitand_i(nqp::bitshiftr_i($triple, 12), 63), 1));
        nqp::push_s(@parts, $bytes_left > 1 ?? nqp::substr($base64_digits, nqp::bitand_i(nqp::bitshiftr_i($triple, 6), 63), 1) !! '=');
        nqp::push_s(@parts, $bytes_left > 2 ?? nqp::substr($base64_digits, nqp::bitand_i($triple, 63), 1) !! '=');
        $index := $index + 3;
    }
    nqp::join('', @parts)
}
sub read_u32($bytes, int $at) {
    nqp::atpos_i($bytes, $at) + nqp::atpos_i($bytes, $at + 1) * 256 + nqp::atpos_i($bytes, $at + 2) * 65536 + nqp::atpos_i($bytes, $at + 3) * 16777216
}
sub write_u32($bytes, int $at, int $value) {
    nqp::bindpos_i($bytes, $at, nqp::bitand_i($value, 255));
    nqp::bindpos_i($bytes, $at + 1, nqp::bitand_i(nqp::bitshiftr_i($value, 8), 255));
    nqp::bindpos_i($bytes, $at + 2, nqp::bitand_i(nqp::bitshiftr_i($value, 16), 255));
    nqp::bindpos_i($bytes, $at + 3, nqp::bitand_i(nqp::bitshiftr_i($value, 24), 255));
}

# The integer encoding of MVM_serialization_write_int and its reading.
sub varint_bytes(int $value) {
    return nqp::list_i(128 + $value + 1) if $value >= -1 && $value <= 126;
    my int $magnitude := $value < 0 ?? -$value - 1 !! $value;
    my int $rest := 1;
    while $rest < 8 && nqp::bitshiftr_i($magnitude, 8 * $rest + 3) != 0 { $rest++ }
    my @bytes := nqp::list_i();
    if $rest == 8 {
        nqp::push_i(@bytes, 0);
        my int $index := 0;
        while $index < 8 { nqp::push_i(@bytes, nqp::bitand_i(nqp::bitshiftr_i($value, 8 * $index), 255)); $index++ }
        return @bytes;
    }
    nqp::push_i(@bytes, nqp::bitor_i(nqp::bitshiftl_i($rest, 4), nqp::bitand_i(nqp::bitshiftr_i($value, 8 * $rest), 15)));
    my int $index := 0;
    while $index < $rest { nqp::push_i(@bytes, nqp::bitand_i(nqp::bitshiftr_i($value, 8 * $index), 255)); $index++ }
    @bytes
}
# A reader of a row: the blob and a cursor.
my $row_blob;
my int $row_at := 0;
sub read_varint() {
    my int $first := nqp::atpos_i($row_blob, $row_at++);
    return $first - 129 if nqp::bitand_i($first, 128);
    my int $need := nqp::bitshiftr_i($first, 4);
    my int $value := 0;
    if $need == 0 {
        my int $index := 0;
        while $index < 8 { $value := nqp::bitor_i($value, nqp::bitshiftl_i(nqp::atpos_i($row_blob, $row_at + $index), 8 * $index)); $index++ }
        $row_at := $row_at + 8;
        return $value;
    }
    $value := nqp::bitshiftl_i(nqp::bitand_i($first, 15), 8 * $need);
    my int $index := 0;
    while $index < $need { $value := nqp::bitor_i($value, nqp::bitshiftl_i(nqp::atpos_i($row_blob, $row_at + $index), 8 * $index)); $index++ }
    $row_at := $row_at + $need;
    # Sign-extend from bit 8 * need + 3.
    my int $unused_bits := 64 - (8 * $need + 4);
    nqp::bitshiftr_i(nqp::bitshiftl_i($value, $unused_bits), $unused_bits)
}
# The bytes of what the reader passes over, as a list.
sub bytes_from(int $start) {
    my @bytes := nqp::list_i();
    my int $index := $start;
    while $index < $row_at { nqp::push_i(@bytes, nqp::atpos_i($row_blob, $index)); $index++ }
    @bytes
}
sub skip_locate() {
    # A locate is one integer, or the overflow marker and two.
    if read_varint() == nqp::bitshiftl_i(0xFFF, 20) { read_varint(); read_varint() }
}
sub skip_str() {
    my int $low := nqp::atpos_i($row_blob, $row_at);
    my int $high := nqp::atpos_i($row_blob, $row_at + 1);
    $row_at := $row_at + 2;
    $row_at := $row_at + 2 if nqp::bitand_i($high, 128);
}
sub skip_ref() {
    my int $discriminator := nqp::atpos_i($row_blob, $row_at++);
    if $discriminator == 1 || $discriminator == 3 { }
    elsif $discriminator == 2 { skip_locate() }
    elsif $discriminator == 4 { read_varint() }
    elsif $discriminator == 6 { skip_str() }
    elsif $discriminator == 7 { my int $count := read_varint(); while $count-- > 0 { skip_ref() } }
    elsif $discriminator == 10 { my int $count := read_varint(); while $count-- > 0 { skip_str(); skip_ref() } }
    else { nqp::die("p6opaque-errors.nqp: a reference of kind $discriminator in the row") }
}
# The fields of a P6opaque row (serialize_repr_data's order), each as the
# bytes it was written as (a list of integers), keyed by field.
sub parse_row($blob, int $at) {
    $row_blob := $blob;
    $row_at := $at;
    my %row := nqp::hash();
    my int $start := $row_at;
    my int $num_attributes := read_varint();
    %row<num_attributes> := bytes_from($start);
    my @attributes := nqp::list();
    my int $index := 0;
    while $index < $num_attributes {
        $start := $row_at;
        skip_locate() if read_varint();
        nqp::push(@attributes, bytes_from($start));
        $index++;
    }
    %row<attributes> := @attributes;
    $start := $row_at; read_varint(); %row<mi> := bytes_from($start);
    $start := $row_at;
    if read_varint() { $index := 0; while $index < $num_attributes { skip_ref(); $index++ } }
    %row<auto_viv> := bytes_from($start);
    for nqp::list_s('int_box', 'uint_box', 'num_box', 'str_box') -> $field { $start := $row_at; read_varint(); %row{$field} := bytes_from($start) }
    $start := $row_at;
    if read_varint() { $index := 0; while $index < $num_attributes { read_varint(); read_varint(); $index++ } }
    %row<unbox_slots> := bytes_from($start);
    $start := $row_at;
    my int $num_classes := read_varint();
    %row<num_classes> := bytes_from($start);
    my @classes := nqp::list();
    $index := 0;
    while $index < $num_classes {
        my %class := nqp::hash();
        $start := $row_at; skip_ref(); %class<key> := bytes_from($start);
        $start := $row_at;
        my int $class_attributes := read_varint();
        %class<num_attrs> := bytes_from($start);
        my @names := nqp::list();
        while $class_attributes-- > 0 {
            $start := $row_at; skip_str(); my @name := bytes_from($start);
            $start := $row_at; read_varint();
            nqp::push(@names, nqp::list(@name, bytes_from($start)));
        }
        %class<names> := @names;
        nqp::push(@classes, %class);
        $index++;
    }
    %row<classes> := @classes;
    $start := $row_at; read_varint(); %row<pos_del> := bytes_from($start);
    $start := $row_at; read_varint(); %row<ass_del> := bytes_from($start);
    %row<length> := $row_at - $at;
    %row
}
sub append(@to, @bytes) { for @bytes -> $byte { nqp::push_i(@to, $byte) } }
sub emit_row(%row) {
    my @bytes := nqp::list_i();
    append(@bytes, %row<num_attributes>);
    for %row<attributes> -> @attribute { append(@bytes, @attribute) }
    append(@bytes, %row<mi>);
    append(@bytes, %row<auto_viv>);
    for nqp::list_s('int_box', 'uint_box', 'num_box', 'str_box', 'unbox_slots', 'num_classes') -> $field { append(@bytes, %row{$field}) }
    for %row<classes> -> %class {
        append(@bytes, %class<key>);
        append(@bytes, %class<num_attrs>);
        for %class<names> -> @name { append(@bytes, @name[0]); append(@bytes, @name[1]) }
    }
    append(@bytes, %row<pos_del>);
    append(@bytes, %row<ass_del>);
    @bytes
}
# A copy of $blob whose first STable's REPR data ($old_length bytes) is
# replaced by @repr_data_bytes, the offsets behind it moved (as
# p6-serial.nqp's with_repr_data does).
sub repr_data_at($blob) { read_u32($blob, 20) + read_u32($blob, read_u32($blob, 12) + 8) }
sub with_repr_data($blob, int $old_length, @repr_data_bytes) {
    my int $stables_table := read_u32($blob, 12);
    my int $stable_count := read_u32($blob, 16);
    my int $repr_data_offset := read_u32($blob, $stables_table + 8);
    my int $at := repr_data_at($blob);
    my $crafted := nqp::create($bytes_type);
    my int $index := 0;
    while $index < $at { nqp::push_i($crafted, nqp::atpos_i($blob, $index)); $index++ }
    for @repr_data_bytes -> $byte { nqp::push_i($crafted, $byte) }
    $index := $at + $old_length;
    my int $blob_size := nqp::elems($blob);
    while $index < $blob_size { nqp::push_i($crafted, nqp::atpos_i($blob, $index)); $index++ }
    my int $moved_by := nqp::elems(@repr_data_bytes) - $old_length;
    my int $row := 0;
    while $row < $stable_count {
        for (4, 8) -> $row_field {
            my int $field_at := $stables_table + 12 * $row + $row_field;
            my int $offset := read_u32($crafted, $field_at);
            write_u32($crafted, $field_at, $offset + $moved_by) if $offset > $repr_data_offset;
        }
        $row++;
    }
    for (24, 32, 36, 44, 52, 56, 64) -> $header_field {
        write_u32($crafted, $header_field, read_u32($crafted, $header_field) + $moved_by);
    }
    $crafted
}

# The row that is crafted: a class with an object attribute (slot 0), an
# int64 (slot 1) and a str (slot 2), one object of it; the attribute types
# are objects of the context, so the row names their STables.
my $crafted_class := one_class(new_opaque('Crafted'), nqp::list(nqp::hash('name', '$!obj'),
    nqp::hash('name', '$!int', 'type', $int64_type), nqp::hash('name', '$!str', 'type', $str_type)));
my $crafted_object := nqp::create($crafted_class);
nqp::bindattr_i($crafted_object, $crafted_class, '$!int', 5);
my @written := serialize(nqp::list($crafted_class, $int64_type, $str_type, $crafted_object));
my $written_blob := @written[0];
my @written_heap := @written[1];
my %written_row := parse_row($written_blob, repr_data_at($written_blob));
# A copy of the row's fields, to change.
sub row_copy() {
    my %copy := nqp::hash();
    for %written_row { %copy{$_.key} := $_.value }
    my @classes := nqp::list();
    for %written_row<classes> -> %class {
        my %class_copy := nqp::hash();
        for %class { %class_copy{$_.key} := $_.value }
        my @names := nqp::list();
        for %class<names> -> @name { nqp::push(@names, nqp::list(@name[0], @name[1])) }
        %class_copy<names> := @names;
        nqp::push(@classes, %class_copy);
    }
    %copy<classes> := @classes;
    my @attributes := nqp::list();
    for %written_row<attributes> -> @attribute { nqp::push(@attributes, @attribute) }
    %copy<attributes> := @attributes;
    %copy
}
# Reads a blob whose row is the one given and describes what came back.
sub read_crafted(%row) {
    my $blob := with_repr_data($written_blob, %written_row<length>, emit_row(%row));
    my $context := nqp::createsc('P6OPAQUE_ERRORS_READ_' ~ $context_number++);
    nqp::push(@kept_contexts, $context);
    nqp::deserialize(bytes_to_base64($blob), $context, @written_heap, nqp::list(), nqp::null());
    my $class := nqp::scgetobj($context, 0);
    my $read_object := nqp::scgetobj($context, 3);
    'read: int ' ~ nqp::getattr_i($read_object, $class, '$!int')
}
# The control: the row as written reads back.
t('reader.control', {
    nqp::elems(emit_row(row_copy())) == %written_row<length> ?? read_crafted(row_copy()) !! 'the row was not parsed back'
});
# deserialize_stable_size: the number of attributes, the object size.
t('reader.attributes.negative', { my %row := row_copy(); %row<num_attributes> := varint_bytes(-1); read_crafted(%row) });
t('reader.attributes.too.many', { my %row := row_copy(); %row<num_attributes> := varint_bytes(32769); read_crafted(%row) });
t('reader.object.too.large', {
    my %row := row_copy();
    %row<num_attributes> := varint_bytes(8200);
    my @attributes := nqp::list();
    my int $index := 0;
    while $index < 8200 { nqp::push(@attributes, varint_bytes(0)); $index++ }
    %row<attributes> := @attributes;
    read_crafted(%row)
});
# deserialize_repr_data: a flattened attribute of a type that is not
# inlineable (the class's own STable, the first of the context).
t('reader.flattened.not.inlineable', {
    my %row := row_copy();
    my @attribute := varint_bytes(1);
    append(@attribute, varint_bytes(0));
    %row<attributes>[0] := @attribute;
    read_crafted(%row)
});
# The slot numbers: each kind below its lowest and at the count.
for nqp::list(nqp::list('int_box', -2), nqp::list('uint_box', 3), nqp::list('num_box', -2), nqp::list('str_box', 3),
        nqp::list('pos_del', 3), nqp::list('ass_del', -2)) -> @slot_case {
    t('reader.slot.' ~ @slot_case[0] ~ '.' ~ @slot_case[1], { my %row := row_copy(); %row{@slot_case[0]} := varint_bytes(@slot_case[1]); read_crafted(%row) });
}
sub unbox_pairs(@pairs) {
    my @bytes := varint_bytes(1);
    for @pairs -> $value { append(@bytes, varint_bytes($value)) }
    @bytes
}
t('reader.slot.unbox.3', { my %row := row_copy(); %row<unbox_slots> := unbox_pairs(nqp::list(8, 3, 0, 0, 0, 0)); read_crafted(%row) });
t('reader.slot.unbox.m1', { my %row := row_copy(); %row<unbox_slots> := unbox_pairs(nqp::list(8, -1, 0, 0, 0, 0)); read_crafted(%row) });
t('reader.slot.attribute.name.3', { my %row := row_copy(); %row<classes>[0]<names>[1][1] := varint_bytes(3); read_crafted(%row) });
t('reader.slot.attribute.name.m1', { my %row := row_copy(); %row<classes>[0]<names>[1][1] := varint_bytes(-1); read_crafted(%row) });
# The unbox list: a REPR id out of range, a negative one, a pair that is not
# a box target (REPR P6str for the object attribute), and the filling.
t('reader.unbox.repr.64', { my %row := row_copy(); %row<unbox_slots> := unbox_pairs(nqp::list(64, 1, 0, 0, 0, 0)); read_crafted(%row) });
t('reader.unbox.repr.negative', { my %row := row_copy(); %row<unbox_slots> := unbox_pairs(nqp::list(-1, 1, 0, 0, 0, 0)); read_crafted(%row) });
t('reader.unbox.not.flattened', { my %row := row_copy(); %row<unbox_slots> := unbox_pairs(nqp::list(13, 0, 0, 0, 0, 0)); read_crafted(%row) });
t('reader.unbox.other.repr', { my %row := row_copy(); %row<unbox_slots> := unbox_pairs(nqp::list(13, 1, 0, 0, 0, 0)); read_crafted(%row) });
t('reader.unbox.taken', { my %row := row_copy(); %row<unbox_slots> := unbox_pairs(nqp::list(8, 1, 13, 2, 0, 0)); read_crafted(%row) });
# The name map: the number of classes, a null class key, the number of a
# class's attributes, a null name.
t('reader.classes.negative', { my %row := row_copy(); %row<num_classes> := varint_bytes(-1); read_crafted(%row) });
t('reader.classes.too.many', { my %row := row_copy(); %row<num_classes> := varint_bytes(65536); read_crafted(%row) });
t('reader.class.key.null', { my %row := row_copy(); %row<classes>[0]<key> := nqp::list_i(1); read_crafted(%row) });
t('reader.class.attributes.too.many', { my %row := row_copy(); %row<classes>[0]<num_attrs> := varint_bytes(4); read_crafted(%row) });
t('reader.class.attributes.negative', { my %row := row_copy(); %row<classes>[0]<num_attrs> := varint_bytes(-1); read_crafted(%row) });
t('reader.name.null', { my %row := row_copy(); %row<classes>[0]<names>[2][0] := nqp::list_i(0, 0); read_crafted(%row) });
# The checks on the complete REPR data: a box slot that is not flattened, a
# box slot of a REPR that does not box the kind, a delegate slot that is
# flattened.
t('reader.box.int.not.flattened', { my %row := row_copy(); %row<int_box> := varint_bytes(0); read_crafted(%row) });
t('reader.box.num.of.int', { my %row := row_copy(); %row<num_box> := varint_bytes(1); read_crafted(%row) });
t('reader.box.str.of.int', { my %row := row_copy(); %row<str_box> := varint_bytes(1); read_crafted(%row) });
t('reader.box.uint.of.int', { my %row := row_copy(); %row<uint_box> := varint_bytes(1); read_crafted(%row) });
t('reader.box.int.of.str', { my %row := row_copy(); %row<int_box> := varint_bytes(2); read_crafted(%row) });
t('reader.box.int', { my %row := row_copy(); %row<int_box> := varint_bytes(1); read_crafted(%row) });
t('reader.positional.flattened', { my %row := row_copy(); %row<pos_del> := varint_bytes(1); read_crafted(%row) });
t('reader.associative.flattened', { my %row := row_copy(); %row<ass_del> := varint_bytes(2); read_crafted(%row) });
t('reader.positional', { my %row := row_copy(); %row<pos_del> := varint_bytes(0); read_crafted(%row) });

say('done: p6opaque-errors');
