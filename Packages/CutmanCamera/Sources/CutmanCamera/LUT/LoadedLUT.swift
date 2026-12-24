import Metal

/// A table on the GPU, with what the shaders need to read it.
struct LoadedLUT {
    /// Same layout as in the shaders.
    struct Parameters {
        var domainMin: SIMD4<Float>
        var domainScale: SIMD4<Float>
        /// x = intensity, y = (N-1)/N, z = 0.5/N.
        var values: SIMD4<Float>
    }

    let table: CubeLUT
    let texture: MTLTexture
    private(set) var parameters: Parameters

    init(_ table: CubeLUT, intensity: Float, device: MTLDevice) throws {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        // Filterable on every iPhone, unlike 32-bit float; the entries are 0...1.
        descriptor.pixelFormat = .rgba16Unorm
        descriptor.width = table.size
        descriptor.height = table.size
        descriptor.depth = table.size
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw LUTRendererError.failed("LUT texture")
        }
        var texels: [SIMD4<UInt16>] = []
        texels.reserveCapacity(table.entries.count)
        for entry in table.entries {
            let scaled = (entry * 65535).rounded(.toNearestOrEven)
            texels.append(SIMD4(UInt16(scaled.x), UInt16(scaled.y), UInt16(scaled.z), .max))
        }
        let row = table.size * 8
        texels.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake3D(0, 0, 0, table.size, table.size, table.size), mipmapLevel: 0, slice: 0,
                withBytes: base, bytesPerRow: row, bytesPerImage: row * table.size)
        }
        let side = Float(table.size)
        self.table = table
        self.texture = texture
        parameters = Parameters(
            domainMin: SIMD4(table.domainMin, 0), domainScale: SIMD4(1 / (table.domainMax - table.domainMin), 0),
            values: SIMD4(min(intensity, 1), (side - 1) / side, 0.5 / side, 0))
    }

    /// The same colours, more or less of them: nothing to load again.
    func with(intensity: Float) -> LoadedLUT {
        var copy = self
        copy.parameters.values.x = min(intensity, 1)
        return copy
    }
}
