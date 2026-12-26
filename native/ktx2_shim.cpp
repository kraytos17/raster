// C interface to Basis Universal's KTX2 transcoder, for KHR_texture_basisu.

#include <cstdint>
#include <mutex>

#include <basisu/transcoder/basisu_transcoder.h>

namespace {

// Opens `data`, ready to transcode. Each call has its own transcoder, as
// textures are decoded on several threads.
bool open(basist::ktx2_transcoder &transcoder, const uint8_t *data, size_t size) {
    static std::once_flag once;
    std::call_once(once, [] { basist::basisu_transcoder_init(); });
    return size <= UINT32_MAX && transcoder.init(data, static_cast<uint32_t>(size));
}
}  // namespace

extern "C" {

int rktx_info(const uint8_t *data, size_t size, uint32_t *width, uint32_t *height) {
    basist::ktx2_transcoder transcoder;
    if (!open(transcoder, data, size)) {
        return 0;
    }

    *width = transcoder.get_width();
    *height = transcoder.get_height();
    return 1;
}

// The finest level of the first image as R, G, B, A bytes, row by row.
int rktx_decode(const uint8_t *data, size_t size, uint8_t *rgba, size_t rgba_size) {
    basist::ktx2_transcoder transcoder;
    if (!open(transcoder, data, size) || !transcoder.start_transcoding()) {
        return 0;
    }

    const size_t pixels = static_cast<size_t>(transcoder.get_width()) * transcoder.get_height();
    if (rgba_size < pixels * 4) {
        return 0;
    }
    return transcoder.transcode_image_level(0, 0, 0, rgba, static_cast<uint32_t>(pixels),
                                            basist::transcoder_texture_format::cTFRGBA32);
}
}  // extern "C"
