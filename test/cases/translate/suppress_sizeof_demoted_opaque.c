typedef struct {
  _Atomic int a;
} foo;

_Static_assert(sizeof(foo) == 4, "bad size for foo");

// translate
//
// 2:15: warning: struct demoted to opaque type - unable to translate type of field a
//
// pub const foo = opaque {};
//
// 5:28: warning: unable to translate _Static_assert condition
