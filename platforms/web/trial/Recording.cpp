#include "GraphiteDevice.hpp"
#include "ApplicationFrame.hpp"
#include "include/core/SkPicture.h"
#include "include/core/SkPictureRecorder.h"
#include <emscripten.h>

// Qualification only. No device, presentation surface, or pixel transfer.
extern "C" EMSCRIPTEN_KEEPALIVE int recordFrame(int width, int height, double time) {
    if (web::currentRecorder() || width <= 0 || height <= 0)
        return -1;
    SkPictureRecorder recorder;
    auto canvas = recorder.beginRecording(width, height);
    int result = web::paintFrame(canvas, nullptr, web::applicationPaint(width, height, time));
    if (result < 0)
        return result;
    auto picture = recorder.finishRecordingAsPicture();
    return picture ? picture->approximateOpCount() : 0;
}
