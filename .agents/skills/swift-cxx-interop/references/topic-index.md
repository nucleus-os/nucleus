# Topic index

Both vendored pages preserve the canonical Swift.org content with the site-only Jekyll TOC placeholders expanded into linked Markdown tables of contents. The generated heading tables below provide exact line ranges for agent navigation.

## Mixing Swift and C++

Read `mixing-swift-and-cxx.md` with `sed -n '<start>,<end>p'` using these ranges.

| Lines | Section |
| ---: | --- |
| 9–93 | Table of Contents |
| 94–124 | Introduction |
| 125–139 | Overview |
| 140–156 | ↳ Enabling C++ Interoperability |
| 157–174 | ↳ Importing C++ into Swift |
| 175–234 | ↳ Creating a Clang Module |
| 235–294 | ↳ Working with Imported C++ APIs |
| 295–350 | ↳ Exposing Swift APIs to C++ |
| 351–365 | ↳ Source Stability Guarantees for Mixed-Language Codebases |
| 366–371 | Using C++ Types and Functions in Swift |
| 372–387 | ↳ Calling C++ Functions |
| 388–480 | ↳ C++ Structures and Classes are Value Types by Default |
| 481–510 | ↳ Constructing C++ Types from Swift |
| 511–521 | ↳ Accessing Data Members of a C++ Type |
| 522–526 | ↳ Calling C++ Member Functions |
| 527–560 | ↳ ↳ Constant Member Functions Are `nonmutating` |
| 561–580 | ↳ ↳ Constant Member Functions Must Not Mutate the Object |
| 581–611 | ↳ ↳ Member Functions Returning References Are Unsafe by Default |
| 612–640 | ↳ ↳ Overloaded Member Functions |
| 641–645 | ↳ ↳ Virtual Member Functions |
| 646–649 | ↳ ↳ Static Member Functions |
| 650–672 | ↳ ↳ Bool Conversion Operator |
| 673–712 | ↳ Accessing Inherited Members from Swift |
| 713–772 | ↳ Using C++ Enumerations |
| 773–782 | ↳ Using C++ Type Aliases |
| 783–850 | ↳ Using Class Templates |
| 851–874 | Customizing How C++ Maps to Swift |
| 875–903 | ↳ Renaming C++ APIs in Swift |
| 904–935 | ↳ Mapping Getters and Setters to Computed Properties |
| 936–944 | Extending C++ Types in Swift |
| 945–980 | ↳ Conforming C++ Type to Swift Protocol |
| 981–1069 | ↳ Conforming Class Template to Swift Protocol |
| 1070–1116 | ↳ Accessing Private C++ Members in Swift |
| 1117–1137 | Working with C++ Containers |
| 1138–1189 | ↳ Some C++ Containers Are Swift Collections |
| 1190–1203 | ↳ ↳ Performance Constraints of Automatic Collection Conformance |
| 1204–1221 | ↳ ↳ Conformance Rules for Random Access C++ Collections |
| 1222–1252 | ↳ C++ Containers Can Be Converted to Swift Collections |
| 1253–1266 | ↳ ↳ Conformance Rules for `CxxConvertibleToCollection` Protocol |
| 1267–1305 | ↳ Using Associative Container C++ Types in Swift |
| 1306–1321 | ↳ Recommended Approach for Using C++ Containers |
| 1322–1337 | ↳ ↳ Using C++ Containers in Performance Sensitive Swift Code |
| 1338–1339 | ↳ Best Practices for Working with C++ Containers in Swift |
| 1340–1359 | ↳ ↳ Do Not Use C++ Iterators in Swift |
| 1360–1393 | ↳ ↳ Borrow C++ Containers When Calling Swift Functions |
| 1394–1429 | Mapping C++ Types to Swift Reference Types |
| 1430–1489 | ↳ Shared Reference Types |
| 1490–1553 | ↳ ↳ Calling Conventions when Returning Shared Reference Types from C++ to Swift |
| 1554–1596 | ↳ ↳ Calling Conventions when Passing Shared Reference Types from Swift to C++ |
| 1597–1647 | ↳ ↳ Constructing Shared Reference Types from Swift |
| 1648–1767 | ↳ ↳ Inheritance and Virtual Member Functions |
| 1768–1789 | ↳ ↳ Exposing C++ Shared Reference Types back from Swift |
| 1790–1852 | ↳ ↳ Bridging Smart Pointers to Shared Reference Types |
| 1853–1881 | ↳ Immortal Reference Types |
| 1882–1908 | ↳ Unsafe Reference Types |
| 1909–1913 | Using C++ Standard Library from Swift |
| 1914–1926 | ↳ Importing C++ Standard Library |
| 1927–1956 | ↳ Using `std::string` |
| 1957–1973 | ↳ Using `std::optional` |
| 1974–2001 | ↳ Using `std::function` |
| 2002–2044 | Working with C++ References and View Types in Swift |
| 2045–2080 | ↳ C++ Types Considered to Be References or View Types by Swift |
| 2081–2148 | ↳ Safely Accessing References with Dependent Lifetime |
| 2149–2159 | ↳ Using Methods That Return References and Views with Independent Lifetime |
| 2160–2180 | ↳ ↳ Annotating Methods Returning Independent References or Views |
| 2181–2186 | ↳ ↳ Annotating C++ Structures or Classes as Self Contained |
| 2187–2202 | Accessing Swift APIs from C++ |
| 2203–2208 | Using Swift Types and Functions from C++ |
| 2209–2237 | ↳ Calling Swift Functions |
| 2238–2252 | ↳ Using Swift Structures In C++ |
| 2253–2287 | ↳ ↳ Creating a Swift Structure in C++ |
| 2288–2344 | ↳ Using Swift Classes in C++ |
| 2345–2398 | ↳ Using Swift Enumerations in C++ |
| 2399–2448 | ↳ ↳ Using Enumerations with Associated Values |
| 2449–2455 | ↳ Calling Swift Methods |
| 2456–2476 | ↳ Accessing Swift Properties in C++ |
| 2477–2483 | Using Swift Standard Library Types from C++ |
| 2484–2527 | ↳ Using Swift `String` in C++ |
| 2528–2589 | ↳ Using Swift `Array` in C++ |
| 2590–2640 | ↳ Using Swift `Optional` in C++ |
| 2641–2645 | Appendix |
| 2646–2669 | ↳ List of Customization Macros in `<swift/bridging>` |
| 2670–2693 | Document Revision History |

Use `rg -n '^##+ ' references/mixing-swift-and-cxx.md` for direct heading lookup.

## Safely Mixing Swift and C/C++

Read `safe-interop.md` with `sed -n '<start>,<end>p'` using these ranges.

| Lines | Section |
| ---: | --- |
| 9–24 | Table of Contents |
| 25–46 | Introduction |
| 47–54 | Overview |
| 55–121 | ↳ Annotating Foreign Types |
| 122–174 | ↳ Annotating C++ APIs |
| 175–263 | Escapability Annotations in Detail |
| 264–394 | Lifetime Annotations in Detail |
| 395–417 | Safe Overloads for Annotated Spans and Pointers |
| 418–441 | ↳ Safe Overloads for C++ `std::span` |
| 442–449 | ↳ Safe Overloads for Pointers |
| 450–510 | ↳ ↳ Annotating Pointers with Bounds Annotations |
| 511–602 | ↳ ↳ Lifetime Annotations for Pointers |
| 603–625 | ↳ ↳ Bounds Annotations using API Notes |
| 626–636 | ↳ ↳ Limitations |

Use `rg -n '^##+ ' references/safe-interop.md` for direct heading lookup.

## Live companion pages

These companion pages are not duplicated here:

- [Supported features and constraints](https://www.swift.org/documentation/cxx-interop/status/)
- [Mixed-language project and build setup](https://www.swift.org/documentation/cxx-interop/project-build-setup/)

Consult them for toolchain/platform support, current limitations, and build-system behavior that may have changed after the vendored revision.
