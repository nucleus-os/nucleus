#pragma once

#include <string>
#include <vector>

/// Joins words with a space, through an exception thrown and caught here.
std::string joined(const std::vector<std::string> &words);

/// Words C++ owns, for Swift to hold and hand back.
std::vector<std::string> words();

/// Numbers Swift fills: it names a C++ template only through an alias.
using Numbers = std::vector<int>;

/// The sum a Swift object reports after C++ adds each number to it.
long long tallied(const Numbers &numbers);

/// The element at index, which the standard library checks.
int element(const Numbers &numbers, std::size_t index);
