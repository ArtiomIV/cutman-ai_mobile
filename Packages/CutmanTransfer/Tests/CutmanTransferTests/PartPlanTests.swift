import Testing

@testable import CutmanTransfer

private let mib: Int64 = 1024 * 1024

/// (file size, part size) pairs for the coverage test.
private let coverageCases: [(Int64, Int64)] = [
    (1, 1), (7, 3), (100, 30), (128, 64), (2_000_000_000, 64 * mib), (5_000_000_123, 64 * mib),
]

@Suite("PartPlan")
struct PartPlanTests {
    @Test("exact multiple of the part size: equal parts, no short last part")
    func exactMultiple() throws {
        let plan = try PartPlan(fileSize: 128 * mib, partSize: 64 * mib)
        #expect(plan.partCount == 2)
        #expect(plan.ranges == [0..<(64 * mib), (64 * mib)..<(128 * mib)])
    }

    @Test("remainder: the last part holds what is left")
    func remainder() throws {
        let plan = try PartPlan(fileSize: 100, partSize: 30)
        #expect(plan.partCount == 4)
        #expect(plan.ranges == [0..<30, 30..<60, 60..<90, 90..<100])
    }

    @Test("file smaller than one part: a single part with the whole file")
    func smallerThanOnePart() throws {
        let plan = try PartPlan(fileSize: 10, partSize: 64 * mib)
        #expect(plan.partCount == 1)
        #expect(plan.ranges == [0..<10])
    }

    @Test("file exactly one part long")
    func exactlyOnePart() throws {
        let plan = try PartPlan(fileSize: 64 * mib, partSize: 64 * mib)
        #expect(plan.partCount == 1)
        #expect(plan.ranges == [0..<(64 * mib)])
    }

    @Test("one byte over a part makes a one-byte last part")
    func oneByteOver() throws {
        let plan = try PartPlan(fileSize: 64 * mib + 1, partSize: 64 * mib)
        #expect(plan.partCount == 2)
        #expect(plan.range(ofPart: 1) == (64 * mib)..<(64 * mib + 1))
    }

    @Test("one-byte file")
    func oneByteFile() throws {
        let plan = try PartPlan(fileSize: 1, partSize: 1)
        #expect(plan.partCount == 1)
        #expect(plan.ranges == [0..<1])
    }

    @Test("zero or negative file size is rejected", arguments: [Int64(0), -1, Int64.min])
    func rejectsFileSize(size: Int64) {
        #expect(throws: PartPlanError.fileSizeNotPositive(size)) {
            try PartPlan(fileSize: size, partSize: 64 * mib)
        }
    }

    @Test("zero or negative part size is rejected", arguments: [Int64(0), -1, Int64.min])
    func rejectsPartSize(size: Int64) {
        #expect(throws: PartPlanError.partSizeNotPositive(size)) {
            try PartPlan(fileSize: 100, partSize: size)
        }
    }

    @Test("indices outside the plan have no range", arguments: [-1, 4, 5, Int.max, Int.min])
    func outOfRangeIndex(index: Int) throws {
        let plan = try PartPlan(fileSize: 100, partSize: 30)
        #expect(plan.range(ofPart: index) == nil)
    }

    @Test(
        "parts are contiguous and cover the file exactly once",
        arguments: coverageCases
    )
    func coversFile(fileSize: Int64, partSize: Int64) throws {
        let plan = try PartPlan(fileSize: fileSize, partSize: partSize)
        let ranges = plan.ranges
        #expect(ranges.count == plan.partCount)
        #expect(ranges.first?.lowerBound == 0)
        #expect(ranges.last?.upperBound == fileSize)
        for (previous, next) in zip(ranges, ranges.dropFirst()) {
            #expect(previous.upperBound == next.lowerBound)
            #expect(previous.count == Int(partSize))
        }
        #expect(ranges.allSatisfy { !$0.isEmpty && $0.count <= Int(partSize) })
    }

    @Test("sizes close to Int64.max do not overflow")
    func hugeSize() throws {
        let plan = try PartPlan(fileSize: Int64.max, partSize: Int64.max - 1)
        #expect(plan.partCount == 2)
        #expect(plan.range(ofPart: 1) == (Int64.max - 1)..<Int64.max)
    }

    @Test("the default part size is 64 MiB")
    func defaultPartSize() throws {
        #expect(PartPlan.defaultPartSize == 64 * mib)
        let plan = try PartPlan(fileSize: 2_000_000_000)
        #expect(plan.partSize == 64 * mib)
        #expect(plan.partCount == 30)
    }
}
