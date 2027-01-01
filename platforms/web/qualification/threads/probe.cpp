#include <atomic>
#include <cerrno>
#include <cstdlib>
#include <emscripten.h>
#include <emscripten/heap.h>
#include <emscripten/threading.h>
#include <pthread.h>

namespace {
constexpr int iterations = 20000;
pthread_t coordinator;
std::atomic<int> result{0};
std::atomic<int> ready{0};
std::atomic<size_t> grownSize{0};
std::atomic<int> destroyed{0};
thread_local int local = 0;
pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
pthread_barrier_t rendezvous;
int total;
#ifdef PROBE_SWIFT
extern "C" void scheduleTask(void (*)(void *), void (*)(int));
extern "C" void runTask(void *);
std::atomic<void *> pending{nullptr};
std::atomic<int> completed{0};
extern "C" void *makeObject(void (*)());
extern "C" void *retainObject(void *);
extern "C" int countVisits(void *);
extern "C" int readObject(void *);
extern "C" void releaseObject(void *);
extern "C" void checkRegistrar(void *, bool);
int visitObject(void *p) {
    void *owned = retainObject(p);
    int value = readObject(owned);
    releaseObject(owned);
    return value;
}
#else
void *makeObject(void (*)()) { return new int(42); }
int visitObject(void *p) { return *static_cast<int *>(p); }
void releaseObject(void *p) {
    delete static_cast<int *>(p);
    ++destroyed;
}
#endif

struct Job {
    int id;
    void *object;
    int *storage;
};

void *exercise(void *raw) {
    auto &job = *static_cast<Job *>(raw);
    local = job.id;
    // Both workers must overlap. The second observes the first holding
    // the mutex before either begins the counted writes.
    if (job.id == 1) pthread_mutex_lock(&lock);
    pthread_barrier_wait(&rendezvous);
    if (job.id == 2 && pthread_mutex_trylock(&lock) != EBUSY) abort();
    pthread_barrier_wait(&rendezvous);
    if (job.id == 1) pthread_mutex_unlock(&lock);
    // Both workers survive growth initiated by a later browser turn.
    ++ready;
    grownSize.wait(0);
    if (emscripten_get_heap_size() != grownSize.load()) abort();
#ifdef PROBE_SWIFT
    checkRegistrar(job.object, job.id == 1);
#endif
    for (int i = 0; i < iterations; ++i) {
        if (visitObject(job.object) != 42 || local != job.id) abort();
        pthread_mutex_lock(&lock);
        ++total;
        pthread_mutex_unlock(&lock);
    }
    if (*job.storage != 100 + job.id) abort();
    delete job.storage;
    return nullptr;
}

void *coordinate(void *object) {
    local = 3;
#ifdef PROBE_SWIFT
    auto job = pending.exchange(nullptr);
    if (!job) abort();
    runTask(job);
    if (completed != 1 || pending) abort();
#endif
    pthread_t threads[2];
    Job jobs[] = {{1, object, new int(101)}, {2, object, new int(102)}};
    if (pthread_barrier_init(&rendezvous, nullptr, 2)) abort();
    for (int i = 0; i < 2; ++i)
        if (pthread_create(&threads[i], nullptr, exercise, &jobs[i])) abort();
    for (auto thread : threads)
        if (pthread_join(thread, nullptr)) abort();
    pthread_barrier_destroy(&rendezvous);
#ifdef PROBE_SWIFT
    if (countVisits(object) != total) abort();
#endif
    releaseObject(object);
    result.store(total == 2 * iterations && destroyed == 1 && local == 3 ? total : -1);
    return nullptr;
}
}

extern "C" EMSCRIPTEN_KEEPALIVE int startProbe() {
    if (!emscripten_has_threading_support() || !emscripten_is_main_browser_thread()) return -1;
    void *object = makeObject([] { ++destroyed; });
#ifdef PROBE_SWIFT
    scheduleTask([](void *job) {
        if (pending.exchange(job)) abort();
    }, [](int cancelled) {
        if (local != 3 || !cancelled) abort();
        ++completed;
    });
#endif
    return pthread_create(&coordinator, nullptr, coordinate, object);
}

extern "C" EMSCRIPTEN_KEEPALIVE int pollProbe() {
    if (local != 0) return -1;
    if (ready == 2 && !grownSize.load()) {
        if (!emscripten_resize_heap(emscripten_get_heap_size() + 65536)) return -2;
        grownSize.store(emscripten_get_heap_size());
        grownSize.notify_all();
    }
    if (!result.load()) return 0;
    int join = pthread_tryjoin_np(coordinator, nullptr);
    if (join == EBUSY) return 0;
    return join == 0 ? result.load() : -3;
}
