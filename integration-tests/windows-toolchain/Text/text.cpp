#include "text.hpp"

#include <algorithm>
#include <stdexcept>

#include "Counting-Swift.h"

std::vector<std::string> words() { return {"swift", "and", "c++"}; }

std::string joined(const std::vector<std::string> &words) {
    std::string all;
    for (const auto &word : words) {
        all += (all.empty() ? "" : " ") + word;
    }
    try {
        throw std::runtime_error(all);
    } catch (const std::exception &caught) {
        return caught.what();
    }
}

int element(const Numbers &numbers, std::size_t index) { return numbers[index]; }

long long tallied(const Numbers &numbers) {
    auto tally = Counting::Tally::init();
    std::for_each(numbers.begin(), numbers.end(), [&](int number) { tally.add(number); });
    return tally.getSum();
}
