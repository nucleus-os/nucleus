#include <NitroLayout/Layout.h>
#include <chrono>
#include <fstream>
#include <limits>
#include <string_view>
#include <vector>

using Clock = std::chrono::steady_clock;
using NS = std::chrono::nanoseconds;

enum Kind { Item, Row, Column, Measured, Flexible };
struct Spec {
    size_t parent;
    NLSize size;
    int kind;
};
struct Change {
    size_t index;
    NLSize size;
};
struct Edit {
    int action;
    float viewport;
    std::vector<Change> changes;
};

struct View {
    NLNodeRef node;
    NLSize size;
    NLFrame frame{};
};

static NLSize measure(void* context, float, NLConstraintMode, float, NLConstraintMode) {
    return static_cast<View*>(context)->size;
}

static void deliver(void* context, float x, float y, float width, float height) {
    static_cast<View*>(context)->frame = {x, y, width, height};
}

static std::vector<View> mount(const std::vector<Spec>& specs, bool wrap) {
    // The provider borrows each View's address until node destruction.
    std::vector<View> views(specs.size());
    for (size_t i = 0; i < views.size(); ++i) {
        auto& view = views[i];
        const auto& spec = specs[i];
        auto node = view.node = NLCreate(1);
        view.size = spec.size;
        NLSetFrameCallback(node, &view, deliver);
        NLSetFlexDirection(node, spec.kind == Column ? NLColumn : NLRow);
        NLSetAlignItems(node, NLAlignStart);
        NLSetFlexWrap(node, wrap ? NLWrap : NLNoWrap);
        NLSetFlexShrink(node, 0);
        if (spec.kind == Measured) {
            NLSetMeasureCallback(node, &view, measure);
        } else {
            NLSetHeight(node, spec.size.height, NLPoint);
            if (spec.kind == Flexible) {
                NLSetWidth(node, 0, NLPoint);
                NLSetFlexGrow(node, 1);
            } else if (i) {
                NLSetWidth(node, spec.size.width, NLPoint);
            }
        }
        if (i) NLAppendChild(views.at(spec.parent).node, node);
    }
    return views;
}

static void removeTree(std::vector<View>& views) {
    for (auto it = views.rbegin(); it != views.rend(); ++it) {
        if (auto parent = NLParent(it->node)) NLRemoveChild(parent, it->node);
        NLDestroy(it->node);
    }
    std::vector<View>().swap(views);
}

struct Sample {
    NS construct, layout, apply;
};

int main(int argc, char** argv) {
    if (argc != 4) return 1;
    std::ifstream input(argv[1]);
    std::ofstream output(argv[2]);
    output.precision(std::numeric_limits<float>::max_digits10);
    const bool verify = std::string_view(argv[3]) == "verify";
    size_t count, steps;
    bool wrap;
    if (!(input >> count >> wrap >> steps)) return 1;
    std::vector<Spec> specs(count);
    for (auto& s : specs) {
        if (!(input >> s.parent >> s.size.width >> s.size.height >> s.kind)) return 1;
    }
    std::vector<Edit> edits(steps);
    for (auto& edit : edits) {
        size_t changes;
        if (!(input >> edit.action >> edit.viewport >> changes)) return 1;
        edit.changes.resize(changes);
        for (auto& c : edit.changes) {
            if (!(input >> c.index >> c.size.width >> c.size.height)) return 1;
        }
    }
    std::vector<View> views;
    std::vector<Sample> samples;
    samples.reserve(steps);
    for (const auto& edit : edits) {
        const auto start = Clock::now();
        if (edit.action == 2) {
            removeTree(views);
            samples.push_back({{}, std::chrono::duration_cast<NS>(Clock::now() - start), {}});
        } else {
            auto ready = start;
            if (edit.action == 1) {
                views = mount(specs, wrap);
                ready = Clock::now();
            }
            for (const auto& c : edit.changes) {
                auto& view = views.at(c.index);
                if (specs[c.index].kind == Measured) {
                    view.size = c.size;
                    NLMarkDirty(view.node);
                } else {
                    if (c.size.width != view.size.width) NLSetWidth(view.node, c.size.width, NLPoint);
                    if (c.size.height != view.size.height) NLSetHeight(view.node, c.size.height, NLPoint);
                    view.size = c.size;
                }
            }
            NLSolve(views[0].node, edit.viewport, specs[0].size.height);
            const auto solved = Clock::now();
            NLApplyLayout(views[0].node);
            const auto done = Clock::now();
            samples.push_back({std::chrono::duration_cast<NS>(ready - start),
                               std::chrono::duration_cast<NS>(solved - ready),
                               std::chrono::duration_cast<NS>(done - solved)});
        }
        if (verify) {
            output << views.size() << '\n';
            // Reading the provider directly would hide missed callbacks.
            for (const auto& view : views) {
                const auto& f = view.frame;
                output << f.x << ' ' << f.y << ' ' << f.width << ' ' << f.height << '\n';
            }
        }
    }
    if (!verify) {
        for (const auto& s : samples) {
            output << s.construct.count() << ' ' << s.layout.count() << ' ' << s.apply.count() << '\n';
        }
    }
    return output.flush() && views.empty() ? 0 : 1;
}
