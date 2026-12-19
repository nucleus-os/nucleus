#include <atomic>
#include <cerrno>
#include <cstdlib>
#include <emscripten.h>
#include <emscripten/threading.h>
#include <pthread.h>

extern "C" void countedVisit();
extern "C" int totalVisits();

extern "C" void holdLock(void (*)());
extern "C" void *beginScene(int);
extern "C" int editScene();
extern "C" void *resumeScene();
extern "C" int drainScene();
extern "C" int readMeasurement(int);
extern "C" bool inspectReader(void *, bool);
extern "C" void dropReader(void *);

namespace {
pthread_t threads[2];
std::atomic<int> gate{0};
int joined = 0;
enum class Stage { contention, counting, editing, cancel, closing, drain, done };
Stage stage = Stage::contention;
int batches[2]{}, scene = 0;
void *latest = nullptr;

void signal(int value) {
    gate.store(value);
    gate.notify_all();
}

void *exercise(void *first) {
    if (first) {
        holdLock([] {
            signal(1);
            gate.wait(1);
        });
    } else {
        gate.wait(0);
        gate.wait(1);
    }
    for (int i = 0; i < 20000; ++i) countedVisit();
    return nullptr;
}

// The old preparation is cancelled at a checkpoint. Recheck its original
// revision after all edits before dropping the last lease on this pthread.
void *prepare(void *reader) {
    if (emscripten_is_main_browser_thread() || !inspectReader(reader, false)) abort();
    // One acknowledgement per edit group. Only the worker waits.
    for (;;) {
        signal(1);
        gate.wait(1);
        if (!inspectReader(reader, false)) abort();
        if (gate == 3) break;
        if (gate != 2) abort();
    }
    dropReader(reader);
    // Returning capacity must let the document publish before this
    // pthread exits. The second scene reuses this same consumer.
    gate.wait(3);
    if (gate == 5) {
        if (!inspectReader(latest, true)) abort();
        dropReader(latest);
    } else if (gate != 4) abort();
    return nullptr;
}

void *finish(void *reader) {
    if (emscripten_is_main_browser_thread() || !inspectReader(reader, true)) abort();
    dropReader(reader);
    return nullptr;
}

void begin() {
    gate = 0;
    if (pthread_create(threads, nullptr, prepare, beginScene(scene ? 10000 : 1000))) abort();
    stage = Stage::editing;
}

bool finished(pthread_t thread) {
    int status = pthread_tryjoin_np(thread, nullptr);
    if (status == EBUSY) return false;
    if (status != 0) abort();
    return true;
}
}

extern "C" EMSCRIPTEN_KEEPALIVE int startProbe() {
    if (!emscripten_is_main_browser_thread()) return -1;
    if (pthread_create(threads, nullptr, exercise, threads)) return -2;
    return pthread_create(threads + 1, nullptr, exercise, nullptr);
}

extern "C" EMSCRIPTEN_KEEPALIVE int sceneMetric(int index) {
    if (index < 0 || index >= 10) return -1;
    return index < 8 ? readMeasurement(index) : batches[index - 8];
}

extern "C" EMSCRIPTEN_KEEPALIVE int pollProbe() {
    if (!emscripten_is_main_browser_thread()) return -1;
    switch (stage) {
    case Stage::contention:
        if (gate != 1) break;
        if (totalVisits() != -1) return -2;
        signal(2);
        stage = Stage::counting;
        break;
    case Stage::counting:
        while (joined < 2) {
            if (!finished(threads[joined])) return 0;
            ++joined;
        }
        if (totalVisits() != 40000) return -3;
        begin();
        break;
    case Stage::editing:
        if (gate != 1) break;
        if (editScene()) {
            signal(3);
            stage = Stage::cancel;
        } else signal(2);
        break;
    case Stage::cancel:
        latest = resumeScene();
        if (!latest) break;
        // The publication owner has closed. Either finish in place or
        // retire the cancelled worker and start a fresh reader.
        signal(scene ? 5 : 4);
        stage = Stage::closing;
        break;
    case Stage::closing:
        if (!finished(threads[0])) break;
        if (!scene && latest) {
            if (pthread_create(threads, nullptr, finish, latest)) return -4;
            latest = nullptr;
            break;
        }
        latest = nullptr;
        stage = Stage::drain;
        break;
    case Stage::drain:
        ++batches[scene];
        if (!drainScene()) break;
        if (++scene == 2) stage = Stage::done;
        else begin();
        break;
    case Stage::done:
        return totalVisits();
    }
    return 0;
}
