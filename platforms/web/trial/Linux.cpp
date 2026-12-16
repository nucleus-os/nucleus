// GTK supplies only a native window, frame clock, input and presentation.
// All widgets and drawing, including headless checks, run through paintUI.
#include "include/core/SkCanvas.h"

extern "C" int paintUI(const void *, double, double, double, int, double, double);
extern "C" void reportUI(double, double, double, double);
extern "C" int closeUI();
#include "DrawingPriv.hpp"
#include <gtk/gtk.h>
#include <algorithm>
#include <deque>
#include <cstring>

struct Event {
    int action;
    double x, y;
};
struct Host {
    GtkWindow *window = nullptr;
    GtkWidget *area = nullptr;
    std::deque<Event> events;
    int flags = 0;
    int checkStep = -1;
    double last = 0, fps = 0, render = 0, present = 0;
    void push(Event event) {
        if (event.action == 3 && !events.empty() && events.back().action == 3)
            events.pop_back();
        events.push_back(event);
        gtk_widget_queue_draw(area);
    }
    bool frame(cairo_t *cr, int w, int h, double now, Event event) {
        const auto begin = g_get_monotonic_time();
        auto *buffer = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
        if (cairo_surface_status(buffer) != CAIRO_STATUS_SUCCESS) {
            cairo_surface_destroy(buffer);
            return false;
        }
        {
            auto impl = std::make_shared<nucleus::skia::Surface::Impl>();
            impl->surface = SkSurfaces::WrapPixels(SkImageInfo::MakeN32Premul(w, h),
                                                   cairo_image_surface_get_data(buffer),
                                                   cairo_image_surface_get_stride(buffer));
            if (!impl->surface) {
                cairo_surface_destroy(buffer);
                return false;
            }
            auto canvas = nucleus::skia::Surface(impl).getCanvas();
            auto *raw = impl->surface->getCanvas();
            raw->clear(0xff101014);
            reportUI(fps, render, present, 4.0 * w * h / 1e6);
            flags = paintUI(&canvas, w, h, now, event.action, event.x, event.y);
        }
        const auto painted = g_get_monotonic_time();
        cairo_surface_mark_dirty(buffer);
        cairo_set_source_surface(cr, buffer, 0, 0);
        cairo_paint(cr);
        cairo_surface_destroy(buffer);
        if (flags < 0) {
            g_printerr("Scene failed %d\n", flags);
            return false;
        }
        if (last && now > last)
            fps = 1000 / (now - last);
        last = now;
        render = (painted - begin) / 1e3;
        present = (g_get_monotonic_time() - painted) / 1e3;
        return true;
    }
};

static void draw(GtkDrawingArea *, cairo_t *cr, int width, int height, gpointer data) {
    auto &host = *static_cast<Host *>(data);
    Event event{};
    if (!host.events.empty()) {
        event = host.events.front();
        host.events.pop_front();
    }
    const double now = gdk_frame_clock_get_frame_time(gtk_widget_get_frame_clock(host.area)) / 1e3;
    if (!host.frame(cr, width, height, now, event)) {
        host.flags = 2;
        return;
    }
    if (host.checkStep >= 0) {
        if (host.checkStep == 0 && host.flags >> 3 == 1) {
            host.checkStep = 1;
            host.push({10, 0, 0});
        } else if (host.checkStep == 1 && host.flags >> 3 == 3) {
            host.checkStep = 2;
            host.push({12, 0, 0});
        } else if (host.checkStep == 2 && host.flags >> 3 == 7) {
            host.checkStep = 3;
            g_idle_add(
                [](gpointer window) -> gboolean {
                    gtk_window_close(GTK_WINDOW(window));
                    return G_SOURCE_REMOVE;
                },
                host.window);
        }
    }
    gtk_widget_set_cursor_from_name(host.area, host.flags & 1 ? "pointer" : "default");
    if (host.flags & 4) {
        if (gtk_window_is_fullscreen(host.window))
            gtk_window_unfullscreen(host.window);
        else
            gtk_window_fullscreen(host.window);
    }
}

static void activate(GtkApplication *app, gpointer data) {
    auto &host = *static_cast<Host *>(data);
    host.window = GTK_WINDOW(gtk_application_window_new(app));
    gtk_window_set_title(host.window, "NucleusUI · Rendering lab");
    gtk_window_set_default_size(host.window, 1340, 820);
    host.area = gtk_drawing_area_new();
    gtk_widget_set_size_request(host.area, 360, 694);
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(host.area), draw, data, nullptr);
    gtk_widget_add_tick_callback(
        host.area,
        [](GtkWidget *area, GdkFrameClock *, gpointer data) -> gboolean {
            auto &host = *static_cast<Host *>(data);
            if (!(host.flags & 2) || !host.events.empty())
                gtk_widget_queue_draw(area);
            return G_SOURCE_CONTINUE;
        },
        data, nullptr);
    auto *click = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), 1);
    g_signal_connect(click, "pressed",
                     G_CALLBACK(+[](GtkGestureClick *, int, double x, double y, Host *h) {
                         h->push({1, x, y});
                     }),
                     data);
    g_signal_connect(click, "released",
                     G_CALLBACK(+[](GtkGestureClick *, int, double x, double y, Host *h) {
                         h->push({2, x, y});
                     }),
                     data);
    g_signal_connect(
        click, "cancel",
        G_CALLBACK(+[](GtkGesture *, GdkEventSequence *, Host *h) { h->push({4, -1, -1}); }), data);
    gtk_widget_add_controller(host.area, GTK_EVENT_CONTROLLER(click));
    auto *move = gtk_event_controller_motion_new();
    g_signal_connect(move, "motion",
                     G_CALLBACK(+[](GtkEventControllerMotion *, double x, double y, Host *h) {
                         h->push({3, x, y});
                     }),
                     data);
    g_signal_connect(move, "leave",
                     G_CALLBACK(+[](GtkEventControllerMotion *, Host *h) { h->push({3, -1, -1}); }),
                     data);
    gtk_widget_add_controller(host.area, move);
    auto *key = gtk_event_controller_key_new();
    g_signal_connect(key, "key-pressed",
                     G_CALLBACK(+[](GtkEventControllerKey *, guint code, guint,
                                    GdkModifierType mods, Host *h) -> gboolean {
                         if (mods & (GDK_CONTROL_MASK | GDK_ALT_MASK | GDK_META_MASK))
                             return false;
                         int action;
                         switch (gdk_keyval_to_lower(code)) {
                         case GDK_KEY_space:
                             action = 10;
                             break;
                         case GDK_KEY_Left:
                             action = 11;
                             break;
                         case GDK_KEY_Right:
                             action = 12;
                             break;
                         case GDK_KEY_g:
                             action = 13;
                             break;
                         case GDK_KEY_r:
                             action = 14;
                             break;
                         case GDK_KEY_f:
                             action = 15;
                             break;
                         case GDK_KEY_Escape:
                             gtk_window_unfullscreen(h->window);
                             return true;
                         default:
                             return false;
                         }
                         h->push({action, 0, 0});
                         return true;
                     }),
                     data);
    gtk_widget_add_controller(GTK_WIDGET(host.window), key);
    auto *scroll = gtk_scrolled_window_new();
    gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), host.area);
    g_signal_connect(host.area, "resize", G_CALLBACK(+[](GtkDrawingArea *area, int w, int, Host *) {
                         int height = w < 860 ? int(std::min(490., (w - 32) * 1.05) + 730) : 694;
                         gtk_widget_set_size_request(GTK_WIDGET(area), 360, height);
                     }),
                     data);
    gtk_window_set_child(host.window, scroll);
    gtk_window_present(host.window);
}

int main(int argc, char **argv) {
    Host host;
    if (argc == 2 && !strcmp(argv[1], "--check")) {
        double time = 0;
        auto check = [&](const char *name, int expected, Event event, int w = 1340, int h = 820) {
            auto *image = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
            auto *cr = cairo_create(image);
            time += 16;
            bool ok = host.frame(cr, w, h, time, event) && host.flags >> 3 == expected;
            if (name)
                ok = ok && cairo_surface_write_to_png(image, name) == CAIRO_STATUS_SUCCESS;
            cairo_destroy(cr);
            cairo_surface_destroy(image);
            if (!ok)
                g_error("Action %d expected %d got %d", event.action, expected, host.flags);
        };
        check("studio.png", 1, {});
        check("paused.png", 3, {10});
        check(nullptr, 3, {1, 1150, 232});
        check("tide.png", 7, {2, 1150, 232});
        check("clear.png", 6, {13});
        check("reset.png", 1, {14});
        check("mobile.png", 1, {}, 390, 1110);
        check(nullptr, 5, {12}, 390, 1110);
        if (!closeUI())
            return 1;
        check(nullptr, 1, {});
        return closeUI() ? 0 : 1;
    }
    g_setenv("GSK_RENDERER", "cairo", true);
    if (argc == 2 && !strcmp(argv[1], "--window-check")) {
        host.checkStep = 0;
        argc = 1;
    }
    auto *app = gtk_application_new("org.nucleus.LandscapeTrial", G_APPLICATION_NON_UNIQUE);
    g_signal_connect(app, "activate", G_CALLBACK(activate), &host);
    int result = g_application_run(G_APPLICATION(app), argc, argv);
    g_object_unref(app);
    if (!closeUI())
        return 1;
    return host.checkStep == -1 || host.checkStep == 3 ? result : 1;
}
