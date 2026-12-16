#include <NitroLayout/Layout.h>
#include <chrono>
#include <fstream>
#include <limits>
#include <string_view>
#include <vector>

using Clock = std::chrono::steady_clock;

struct Edit {
    float viewport;
    size_t index;
    float width;
};

int main(int argc, char **argv) {
    if (argc != 4) return 1;
    std::ifstream input(argv[1]);
    std::ofstream output(argv[2]);
    output.precision(std::numeric_limits<float>::max_digits10);
    const bool verify = std::string_view(argv[3]) == "verify";
    size_t count, steps;
    bool wrap;
    if (!(input >> count >> wrap >> steps)) return 1;
    std::vector<NLNodeRef> nodes(count);
    float rootHeight = 0;
    for (size_t i = 0; i < count; ++i) {
        size_t parent;
        float width, height;
        if (!(input >> parent >> width >> height)) return 1;
        auto node = nodes[i] = NLCreate(1);
        NLSetFlexDirection(node, NLRow);
        NLSetFlexWrap(node, wrap ? NLWrap : NLNoWrap);
        NLSetFlexShrink(node, 0);
        NLSetHeight(node, height, NLPoint);
        if (i == 0) {
            rootHeight = height;
        } else {
            NLSetWidth(node, width, NLPoint);
            NLAppendChild(nodes.at(parent), node);
        }
    }
    std::vector<Edit> edits(steps);
    for (auto &edit : edits) {
        if (!(input >> edit.viewport >> edit.index >> edit.width)) return 1;
    }
    std::vector<long long> samples;
    samples.reserve(steps);
    for (auto edit : edits) {
        auto start = Clock::now();
        if (edit.index) NLSetWidth(nodes.at(edit.index), edit.width, NLPoint);
        NLSolve(nodes[0], edit.viewport, rootHeight);
        auto elapsed = Clock::now() - start;
        samples.push_back(std::chrono::duration_cast<std::chrono::nanoseconds>(elapsed).count());
        // Acknowledge dirty results before the next edit. Application and
        // traversal are outside the mutation + solve interval.
        NLApplyLayout(nodes[0]);
        if (verify) {
            for (auto node : nodes) {
                auto f = NLGetFrame(node);
                output << f.x << ' ' << f.y << ' ' << f.width << ' ' << f.height << '\n';
            }
        }
    }
    if (!verify) {
        for (auto ns : samples) output << ns << '\n';
    }
    for (auto it = nodes.rbegin(); it != nodes.rend(); ++it) {
        if (auto parent = NLParent(*it)) NLRemoveChild(parent, *it);
        NLDestroy(*it);
    }
    return output.flush() ? 0 : 1;
}
