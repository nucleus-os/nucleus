#include <hb.h>
#include <hb-ot.h>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <vector>

// The driver owns one measurement thread. Retain the face and scratch
// buffer across callbacks, but shape every requested run from UTF-8.
class Shaper {
    hb_font_t* font;
    hb_buffer_t* buffer;
    std::vector<std::string> labels;
    int64_t units;

public:
    Shaper() {
        auto blob = hb_blob_create_from_file_or_fail(std::getenv("LAYOUT_FONT"));
        if (!blob) std::abort();
        auto face = hb_face_create(blob, 0);
        hb_blob_destroy(blob);
        units = hb_face_get_upem(face);
        font = hb_font_create(face);
        hb_face_destroy(face);
        hb_ot_font_set_funcs(font);
        buffer = hb_buffer_create();
        std::string text(std::getenv("LAYOUT_LABELS"));
        for (size_t offset = 0; offset < text.size();) {
            size_t end = text.find('\n', offset);
            labels.push_back(text.substr(offset, end - offset));
            if (end == std::string::npos) break;
            offset = end + 1;
        }
    }
    ~Shaper() {
        hb_buffer_destroy(buffer);
        hb_font_destroy(font);
    }

    int64_t width(size_t index) {
        const auto& run = labels.at(index);
        hb_buffer_clear_contents(buffer);
        hb_buffer_set_direction(buffer, HB_DIRECTION_LTR);
        hb_buffer_set_script(buffer, HB_SCRIPT_LATIN);
        hb_buffer_set_language(buffer, hb_language_from_string("en", -1));
        hb_buffer_add_utf8(buffer, run.data(), run.size(), 0, run.size());
        hb_shape(font, buffer, nullptr, 0);
        unsigned count;
        auto positions = hb_buffer_get_glyph_positions(buffer, &count);
        auto glyphs = hb_buffer_get_glyph_infos(buffer, nullptr);
        if (!count || !hb_buffer_allocation_successful(buffer)) std::abort();
        int64_t advance = 0;
        for (unsigned i = 0; i < count; ++i) {
            if (!glyphs[i].codepoint) std::abort();
            advance += positions[i].x_advance;
        }
        // Round once after shaping the entire label at 16 logical points.
        return (advance * 16 + units / 2) / units;
    }
};

// Construct the shared resources before the driver's measurement baseline.
extern "C" int64_t layout_shape(int64_t index) {
    static Shaper shaper;
    return index < 0 ? 0 : shaper.width(index);
}
