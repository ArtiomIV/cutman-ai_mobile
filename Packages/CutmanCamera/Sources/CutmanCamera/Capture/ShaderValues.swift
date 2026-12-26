import Metal

extension MTLComputeCommandEncoder {
    /// Hands a value to the shader. Metal wants the whole `stride`, which goes
    /// past the end of a value that closes with a smaller field: `setBytes` on
    /// the value itself would read what lies next to it on the stack.
    func set<Value: BitwiseCopyable>(_ value: Value, index: Int) {
        let length = MemoryLayout<Value>.stride
        withUnsafeTemporaryAllocation(byteCount: length, alignment: MemoryLayout<Value>.alignment) { room in
            guard let start = room.baseAddress else { return }
            room.initializeMemory(as: UInt8.self, repeating: 0)
            start.storeBytes(of: value, as: Value.self)
            setBytes(start, length: length, index: index)
        }
    }
}
