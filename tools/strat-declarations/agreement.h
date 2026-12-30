#define ARE_NUMBERS(Type) (__is_integral(Type) || __is_enum(Type))
template <class Type> constexpr bool is_signed_integer = [] {
  if constexpr (__is_integral(Type)) return Type(-1) < Type(0); else return false;
}();
template <class Type> struct pointee { static constexpr bool is_pointer = false; static constexpr unsigned long bytes = 0; };
template <class Type> struct pointee<Type *> { static constexpr bool is_pointer = true; static constexpr unsigned long bytes = sizeof(Type); };
template <> struct pointee<void *> { static constexpr bool is_pointer = true; static constexpr unsigned long bytes = 0; };
template <> struct pointee<const void *> { static constexpr bool is_pointer = true; static constexpr unsigned long bytes = 0; };
template <class Result, class... Inputs> struct pointee<Result (*)(Inputs...)> {
  static constexpr bool is_pointer = true;
  static constexpr unsigned long bytes = 0;
};
struct nothing {
  template <class Type> static constexpr bool returns = __is_void(Type);
};
template <bool Signed, unsigned long Bytes> struct integer {
  template <class Type> static constexpr bool receives() {
#ifdef _WIN32
    if constexpr (__is_same(Type, LARGE_INTEGER)) return Signed && Bytes == sizeof(Type);
    if constexpr (ARE_NUMBERS(Type) || __is_pointer(Type)) return Bytes == sizeof(Type); else return false;
#else
    if constexpr (ARE_NUMBERS(Type)) return Bytes >= sizeof(Type); else return false;
#endif
  }
  template <class Type> static constexpr bool returns = [] {
#ifdef _WIN32
    if constexpr (__is_pointer(Type)) return !Signed && Bytes == sizeof(Type);
#endif
    if constexpr (ARE_NUMBERS(Type)) return Bytes == sizeof(Type) && Signed == (Type(-1) < Type(0)); else return false;
  }();
};
template <unsigned long Bytes> struct real {
  template <class Type> static constexpr bool receives() {
    if constexpr (__is_floating_point(Type)) return Bytes == sizeof(Type); else return false;
  }
  template <class Type> static constexpr bool returns = receives<Type>();
};
struct address {
  template <class Type> static constexpr bool receives() {
    if constexpr (ARE_NUMBERS(Type)) return sizeof(Type) == 8; else return pointee<Type>::is_pointer;
  }
  template <class Type> static constexpr bool returns = receives<Type>();
};
template <unsigned long Alignment> struct memory {
  template <class Type> static constexpr bool receives() {
#ifdef _WIN32
    if constexpr (pointee<Type>::bytes != 0) {
      if (Alignment < alignof(__remove_pointer(Type))) return false;
    }
#endif
    return pointee<Type>::is_pointer;
  }
};
template <unsigned long Bytes, unsigned long Alignment> struct block {
  template <class Type> static constexpr bool receives() {
    return memory<Alignment>::template receives<Type>() && Bytes >= pointee<Type>::bytes;
  }
};
#ifdef _WIN32
#define STRAT_ABI __attribute__((ms_abi))
#define STRAT_EXPANDED_NAME(name) #name
#define STRAT_CHECK_NAME(name) static_assert(__builtin_strcmp(#name, STRAT_EXPANDED_NAME(name)) == 0, #name " is redirected")
#else
#define STRAT_ABI
#define STRAT_CHECK_NAME(name)
#endif
template <class Output, class... Declared> struct declaration {
  template <class Result, class... Inputs> static constexpr bool agrees() {
    if constexpr (sizeof...(Declared) != sizeof...(Inputs)) return false;
    else return Output::template returns<Result> && (Declared::template receives<Inputs>() && ...);
  }
  template <class Result, class... Inputs> static constexpr bool is_fixed(Result (STRAT_ABI *)(Inputs...)) { return agrees<Result, Inputs...>(); }
  template <class Result, class... Inputs> static constexpr bool is_variadic(Result (STRAT_ABI *)(Inputs..., ...)) { return agrees<Result, Inputs...>(); }
  static constexpr bool is_fixed(...) { return false; }
  static constexpr bool is_variadic(...) { return false; }
};
