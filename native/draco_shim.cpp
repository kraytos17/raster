// C interface to the parts of the Draco decoder that KHR_draco_mesh_compression
// needs. Draco itself only has a C++ interface.

#include <cstdint>
#include <cstring>
#include <exception>
#include <memory>

#include <draco/compression/decode.h>

namespace {

// Writes every point's value of `attribute` as `components` values of type T.
template <typename T>
bool write_values(const draco::Mesh &mesh, const draco::PointAttribute &attribute,
                  uint32_t components, uint8_t *out) {
    T value[4];
    for (draco::PointIndex point(0); point < mesh.num_points(); ++point) {
        if (!attribute.ConvertValue<T>(attribute.mapped_index(point),
                                       static_cast<int8_t>(components), value)) {
            return false;
        }
        std::memcpy(out, value, sizeof(T) * components);
        out += sizeof(T) * components;
    }
    return true;
}
}  // namespace

extern "C" {

// NULL if `data` is not a Draco triangle mesh.
void *rdraco_decode(const uint8_t *data, size_t size) {
    draco::DecoderBuffer buffer;
    buffer.Init(reinterpret_cast<const char *>(data), size);
    // Draco sizes buffers from counts in the header, gigabytes from a few
    // bytes: a failed allocation must not unwind into the caller.
    try {
        draco::Decoder decoder;
        auto mesh = decoder.DecodeMeshFromBuffer(&buffer);
        if (!mesh.ok()) {
            return nullptr;
        }
        return std::move(mesh).value().release();
    } catch (const std::exception &) {
        return nullptr;
    }
}

uint32_t rdraco_points(const void *mesh) {
    return static_cast<const draco::Mesh *>(mesh)->num_points();
}

uint32_t rdraco_faces(const void *mesh) {
    return static_cast<const draco::Mesh *>(mesh)->num_faces();
}

// Three point indices for each face.
void rdraco_indices(const void *handle, uint32_t *out) {
    const draco::Mesh &mesh = *static_cast<const draco::Mesh *>(handle);
    for (draco::FaceIndex face(0); face < mesh.num_faces(); ++face) {
        for (int corner = 0; corner < 3; ++corner) {
            *out++ = mesh.face(face)[corner].value();
        }
    }
}

// The attribute with `unique_id`, one tightly packed element for each point, in
// the glTF `component_type`. `out` holds points * components of them.
int rdraco_attribute(const void *handle, uint32_t unique_id, int component_type,
                     uint32_t components, uint8_t *out) {
    const draco::Mesh &mesh = *static_cast<const draco::Mesh *>(handle);
    const draco::PointAttribute *attribute = mesh.GetAttributeByUniqueId(unique_id);
    if (attribute == nullptr || components < 1 || components > 4 ||
        static_cast<uint32_t>(attribute->num_components()) != components) {
        return 0;
    }
    switch (component_type) {
        case 5120: return write_values<int8_t>(mesh, *attribute, components, out);
        case 5121: return write_values<uint8_t>(mesh, *attribute, components, out);
        case 5122: return write_values<int16_t>(mesh, *attribute, components, out);
        case 5123: return write_values<uint16_t>(mesh, *attribute, components, out);
        case 5125: return write_values<uint32_t>(mesh, *attribute, components, out);
        case 5126: return write_values<float>(mesh, *attribute, components, out);
        default: return 0;
    }
}

void rdraco_free(void *mesh) { delete static_cast<draco::Mesh *>(mesh); }
}  // extern "C"
