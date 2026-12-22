import Foundation

/// Carries video and sound over packets that may get lost, in the order they were sent.
///
/// Every frame or packet of sound is a unit, cut into fragments. Extra fragments repair single losses at once, others are sent
/// again. What takes too long is left out. No clock and no network of its own, so tests can play a bad one.
struct DirectChannel {
    /// Sound has a lane of its own, and so has every window: a loss in one doesn't hold up the others.
    static let soundLane: UInt32 = 0
    static let largestUnit = 4 * 1024 * 1024
    static let fragmentSize = 1100
    /// Fragments one extra one can repair.
    private static let groupSize = 10
    private static let headerSize = 20
    /// How long to go on repairing a keyframe: without it nothing can be shown, and a new one is just as large.
    private static let keyRepairTime = 2.0

    enum Kind: UInt8 { case fragment = 3, feedback = 4 }

    private struct Fragment {
        var lane: UInt32
        var unit: UInt32
        var isKey: Bool
        /// Then `index` is that of the group.
        var isParity: Bool
        var index: Int
        /// Of the whole unit.
        var length: Int
        var payload: Data
        /// When it went out for the first time. A large picture takes a while to get its turn.
        var firstSent: Double?
    }

    private struct Sent {
        var fragment: Fragment
        var time: Double
    }

    private struct Assembly {
        var length: Int
        var isKey: Bool
        var fragments: [Data?]
        var parity: [Int: Data] = [:]
        var firstSeen: Double
        /// When it last got nearer to being whole.
        var lastSeen: Double
        var missing: Int
        var isComplete: Bool { missing == 0 }
    }

    private struct Lane {
        var next: UInt32 = 0
        var units: [UInt32: Assembly] = [:]
    }

    // Sending
    private var urgent = Queue<Fragment>()
    private var queue = Queue<Fragment>()
    private var units: [UInt32: UInt32] = [:]
    private var nextNumber: UInt32 = 0
    private var sent: [UInt32: Sent] = [:]
    private var oldestSent: UInt32 = 0
    private var credit = 0.0
    private var creditTime: Double?
    private var lastProgress = 0.0
    private(set) var pace = DirectPace()

    // Receiving
    private var lanes: [UInt32: Lane] = [:]
    /// Numbers that arrived, newest first.
    private var arrived: [ClosedRange<UInt32>] = []
    private var largestTime = 0.0
    private var feedbackDue: Double?

    /// How long the newest frame would wait before it's sent.
    var delay: Double { Double(urgent.bytes + queue.bytes) / pace.rate }

    // MARK: Sending

    mutating func send(_ data: Data, lane: UInt32, isKey: Bool = false, at now: Double) {
        guard !data.isEmpty, data.count <= Self.largestUnit else { return }
        let unit = units[lane, default: 0]
        units[lane] = unit + 1
        let count = Self.fragments(in: data.count), groups = Self.groups(for: count)
        var parity = [[UInt8]](repeating: [UInt8](repeating: 0, count: min(Self.fragmentSize, data.count)), count: groups)
        func add(_ payload: Data, index: Int, isParity: Bool) {
            let fragment = Fragment(lane: lane, unit: unit, isKey: isKey, isParity: isParity, index: index, length: data.count, payload: payload)
            if lane == Self.soundLane { urgent.append(fragment, size: payload.count) } else { queue.append(fragment, size: payload.count) }
        }
        for index in 0..<count {
            let start = data.startIndex + index * Self.fragmentSize
            let payload = Data(data[start..<min(start + Self.fragmentSize, data.endIndex)])
            Self.combine(payload, into: &parity[index % groups])
            add(payload, index: index, isParity: false)
        }
        for group in 0..<groups { add(Data(parity[group]), index: group, isParity: true) }
    }

    /// The next packet to send now, if any.
    mutating func nextPacket(at now: Double) -> Data? {
        if let feedbackDue, feedbackDue <= now {
            self.feedbackDue = nil
            return feedback(at: now)
        }
        resendIfSilent(at: now)
        guard !urgent.isEmpty || !queue.isEmpty else {
            creditTime = nil
            return nil
        }
        // A little at once, because timers aren't exact.
        credit = min(credit + pace.rate * (now - (creditTime ?? now - 0.01)), max(pace.rate * 0.01, 3000))
        creditTime = now
        guard credit > 0 else {
            pace.wasLimited = true
            return nil
        }
        guard var fragment = urgent.popFirst() ?? queue.popFirst() else { return nil }
        fragment.firstSent = fragment.firstSent ?? now
        let number = nextNumber
        nextNumber += 1
        if sent.isEmpty { lastProgress = now }
        sent[number] = Sent(fragment: fragment, time: now)
        var packet = Data(capacity: Self.headerSize + fragment.payload.count)
        packet.append(Kind.fragment.rawValue)
        packet.append(bigEndian: number)
        packet.append(bigEndian: fragment.lane)
        packet.append(bigEndian: fragment.unit)
        packet.append((fragment.isKey ? 1 : 0) | (fragment.isParity ? 2 : 0))
        packet.append(UInt8(fragment.index >> 8))
        packet.append(UInt8(fragment.index & 0xFF))
        packet.append(bigEndian: UInt32(fragment.length))
        packet.append(fragment.payload)
        credit -= Double(packet.count)
        return packet
    }

    /// When there is something to do again, if nothing arrives before.
    func nextTime(after now: Double) -> Double? {
        var times: [Double] = []
        if let feedbackDue { times.append(feedbackDue) }
        if !urgent.isEmpty || !queue.isEmpty { times.append(now + max(0.002, -credit / pace.rate)) }
        if !sent.isEmpty { times.append(lastProgress + pace.answerTime) }
        if let first = lanes.map({ deadline(of: $0.value, lane: $0.key) }).compactMap({ $0 }).min() { times.append(first) }
        return times.min().map { max($0, now + 0.001) }
    }

    /// Without this, nobody would notice that the last packets of a frame are gone.
    private mutating func resendIfSilent(at now: Double) {
        guard !sent.isEmpty, now - lastProgress > pace.answerTime, let newest = sent.keys.max(), let last = sent[newest] else { return }
        lastProgress = now
        for (number, packet) in sent where now - packet.time > 2 { sent[number] = nil }
        if isWorthRepairing(last.fragment, at: now) { urgent.append(last.fragment, size: last.fragment.payload.count) }
    }

    private func isWorthRepairing(_ fragment: Fragment, at now: Double) -> Bool { now - (fragment.firstSent ?? now) < (fragment.isKey ? Self.keyRepairTime : pace.repairTime) }

    private mutating func handleFeedback(_ body: Data, at now: Double) {
        guard body.count >= 9, let count = body.dropFirst(8).first.map(Int.init), body.count == 9 + count * 8, count > 0 else { return }
        let largest = body.readUInt32(), waited = Double(body.dropFirst(4).readUInt32()) / 1_000_000
        let ranges = (0..<count).compactMap { index -> ClosedRange<UInt32>? in
            let low = body.dropFirst(9 + index * 8).readUInt32(), high = body.dropFirst(13 + index * 8).readUInt32()
            return low <= high ? low...high : nil
        }
        guard let lowest = ranges.map(\.lowerBound).min() else { return }
        if let packet = sent[largest] { pace.measured(max(0, now - packet.time - waited), at: now) }
        for (number, packet) in sent.sorted(by: { $0.key < $1.key }) where number <= largest {
            if ranges.contains(where: { $0.contains(number) }) {
                pace.arrived(bytes: packet.fragment.payload.count + Self.headerSize)
            } else if number + 3 <= largest || number < lowest {
                // Packets overtake each other a little without being lost.
                pace.lost(bytes: packet.fragment.payload.count + Self.headerSize)
                if !packet.fragment.isParity, isWorthRepairing(packet.fragment, at: now) { urgent.append(packet.fragment, size: packet.fragment.payload.count) }
            } else {
                continue
            }
            sent[number] = nil
            lastProgress = now
        }
        pace.adjust(at: now)
    }

    // MARK: Receiving

    /// Returns the units that are whole now, in order within their lane.
    mutating func receive(_ packet: Data, at now: Double) -> [Data] {
        switch packet.first.flatMap(Kind.init) {
        case .feedback: handleFeedback(packet.dropFirst(), at: now)
        case .fragment: return handleFragment(packet.dropFirst(), at: now)
        case nil: break
        }
        return []
    }

    /// Goes on without what never came.
    mutating func giveUp(at now: Double) -> [Data] {
        var result: [Data] = []
        for id in lanes.keys {
            while let deadline = deadline(of: lanes[id]!, lane: id), deadline <= now {
                lanes[id]!.units[lanes[id]!.next] = nil
                lanes[id]!.next = lanes[id]!.units.keys.min() ?? lanes[id]!.next + 1
                result += takeWhole(from: id)
            }
        }
        return result
    }

    /// Everything waits for the next unit: as long as more of it comes, or since the first one after it.
    private func deadline(of lane: Lane, lane id: UInt32) -> Double? {
        if let unit = lane.units[lane.next], unit.isKey { return unit.lastSeen + Self.keyRepairTime / 2 }
        return (lane.units[lane.next]?.lastSeen ?? lane.units.values.map(\.firstSeen).min()).map { $0 + (id == Self.soundLane ? min(pace.repairTime, 0.25) : pace.repairTime) }
    }

    private mutating func handleFragment(_ body: Data, at now: Double) -> [Data] {
        guard body.count > Self.headerSize - 1 else { return [] }
        let number = body.readUInt32(), id = body.dropFirst(4).readUInt32(), unit = body.dropFirst(8).readUInt32()
        let flags = body[body.startIndex + 12], index = Int(body[body.startIndex + 13]) << 8 | Int(body[body.startIndex + 14])
        let length = Int(body.dropFirst(15).readUInt32()), payload = Data(body.dropFirst(Self.headerSize - 1))
        guard note(number, at: now), length > 0, length <= Self.largestUnit else { return [] }
        var lane = lanes[id] ?? Lane()
        defer { lanes[id] = lane }
        guard unit >= lane.next, unit - lane.next < 2048 else { return [] }
        let count = Self.fragments(in: length), groups = Self.groups(for: count)
        var assembly = lane.units[unit] ?? Assembly(length: length, isKey: flags & 1 != 0, fragments: Array(repeating: nil, count: count), firstSeen: now, lastSeen: now, missing: count)
        guard assembly.length == length, !assembly.isComplete else { return [] }
        if flags & 2 != 0 {
            guard index < groups, payload.count == min(Self.fragmentSize, length) else { return [] }
            assembly.parity[index] = payload
            Self.repair(&assembly, group: index)
        } else {
            guard index < count, payload.count == Self.size(of: index, length: length) else { return [] }
            if assembly.fragments[index] == nil {
                assembly.fragments[index] = payload
                assembly.missing -= 1
            }
            Self.repair(&assembly, group: index % groups)
        }
        assembly.lastSeen = now
        lane.units[unit] = assembly
        guard assembly.isComplete else { return [] }
        // Nothing before a keyframe matters any more.
        if assembly.isKey, unit > lane.next {
            lane.units = lane.units.filter { $0.key >= unit }
            lane.next = unit
        }
        return Self.takeWhole(from: &lane)
    }

    private mutating func takeWhole(from id: UInt32) -> [Data] { Self.takeWhole(from: &lanes[id]!) }

    private static func takeWhole(from lane: inout Lane) -> [Data] {
        var result: [Data] = []
        while let unit = lane.units[lane.next], unit.isComplete {
            result.append(unit.fragments.reduce(into: Data(capacity: unit.length)) { $0.append($1 ?? Data()) })
            lane.units[lane.next] = nil
            lane.next += 1
        }
        return result
    }

    /// The extra fragment is all of its group combined, so it stands in for any one of them.
    private static func repair(_ assembly: inout Assembly, group: Int) {
        guard let parity = assembly.parity[group] else { return }
        let groups = groups(for: assembly.fragments.count)
        let members = stride(from: group, to: assembly.fragments.count, by: groups)
        let missing = members.filter { assembly.fragments[$0] == nil }
        guard missing.count == 1 else { return }
        var bytes = [UInt8](parity)
        for index in members { if let fragment = assembly.fragments[index] { combine(fragment, into: &bytes) } }
        assembly.fragments[missing[0]] = Data(bytes.prefix(size(of: missing[0], length: assembly.length)))
        assembly.missing -= 1
    }

    /// Remembers that a packet arrived. False if it did before.
    private mutating func note(_ number: UInt32, at now: Double) -> Bool {
        guard number < .max, !arrived.contains(where: { $0.contains(number) }) else { return false }
        if number > arrived.first?.upperBound ?? 0 || arrived.isEmpty { largestTime = now }
        arrived.append(number...number)
        arrived.sort { $0.lowerBound > $1.lowerBound }
        arrived = arrived.reduce(into: []) { ranges, range in
            if let last = ranges.last, range.upperBound + 1 >= last.lowerBound {
                ranges[ranges.count - 1] = range.lowerBound...last.upperBound
            } else {
                ranges.append(range)
            }
        }
        if arrived.count > 32 { arrived.removeLast(arrived.count - 32) }
        if feedbackDue == nil { feedbackDue = now + 0.01 }
        return true
    }

    private func feedback(at now: Double) -> Data? {
        guard let largest = arrived.first?.upperBound else { return nil }
        var packet = Data([Kind.feedback.rawValue])
        packet.append(bigEndian: largest)
        packet.append(bigEndian: UInt32(min(max(now - largestTime, 0), 10) * 1_000_000))
        packet.append(UInt8(arrived.count))
        for range in arrived {
            packet.append(bigEndian: range.lowerBound)
            packet.append(bigEndian: range.upperBound)
        }
        return packet
    }

    // MARK: Fragments

    private static func fragments(in length: Int) -> Int { (length + fragmentSize - 1) / fragmentSize }
    private static func groups(for count: Int) -> Int { (count + groupSize - 1) / groupSize }
    private static func size(of index: Int, length: Int) -> Int { min(fragmentSize, length - index * fragmentSize) }

    private static func combine(_ data: Data, into bytes: inout [UInt8]) {
        data.withUnsafeBytes { source in
            bytes.withUnsafeMutableBytes { target in for index in 0..<min(source.count, target.count) { target[index] ^= source[index] } }
        }
    }
}

/// First in, first out, without moving everything each time.
private struct Queue<Element> {
    private var items: [(element: Element, size: Int)] = []
    private var head = 0
    private(set) var bytes = 0
    var isEmpty: Bool { head == items.count }

    mutating func append(_ element: Element, size: Int) {
        items.append((element, size))
        bytes += size
    }

    mutating func popFirst() -> Element? {
        guard !isEmpty else { return nil }
        defer {
            head += 1
            if head == items.count || head > 512 {
                items.removeFirst(head)
                head = 0
            }
        }
        bytes -= items[head].size
        return items[head].element
    }
}

/// How fast to send. Faster while packets come through quickly, slower as soon as they queue up somewhere or get lost in numbers.
struct DirectPace: Sendable {
    static let limits = 60_000.0...12_000_000.0

    /// Bytes per second.
    private(set) var rate = 400_000.0
    private(set) var roundTrip = 0.1
    /// Whether more could have been sent since the last adjustment.
    var wasLimited = false
    /// The share of bytes lost lately.
    private(set) var loss = 0.0
    /// Doubles quickly until the first sign of a limit.
    private var isStarting = true
    private var periodStart: Double?
    private var arrivedBytes = 0
    private var lostBytes = 0
    private var fastest = Double.infinity
    /// The shortest round trips of the last few seconds: the network without anything waiting in it.
    private var shortest = (now: Double.infinity, before: Double.infinity, since: 0.0)

    /// Longer than an answer takes.
    var answerTime: Double { roundTrip * 1.5 + 0.03 }
    /// Enough to send something again twice.
    var repairTime: Double { min(max(roundTrip * 3.5, 0.3), 1) }

    mutating func measured(_ time: Double, at now: Double) {
        roundTrip += (time - roundTrip) / 8
        fastest = min(fastest, time)
        if now - shortest.since > 5 { shortest = (time, shortest.now, now) } else { shortest.now = min(shortest.now, time) }
    }

    mutating func arrived(bytes: Int) { arrivedBytes += bytes }
    mutating func lost(bytes: Int) { lostBytes += bytes }

    /// Once per round trip: what changed only shows after that.
    mutating func adjust(at now: Double) {
        guard let start = periodStart else { return periodStart = now }
        guard now - start >= max(roundTrip, 0.05), arrivedBytes + lostBytes > 0 else { return }
        let lost = Double(lostBytes) / Double(arrivedBytes + lostBytes)
        loss += (lost - loss) / 8
        var isSlower = false
        let waiting = fastest - min(shortest.now, shortest.before)
        if lostBytes > 5 * DirectChannel.fragmentSize, lost > 0.1 {
            rate *= 1 - lost / 2
            isSlower = true
        } else if fastest.isFinite, waiting > 0.05 {
            // A burst after a pause says little, so never far below what just worked.
            rate = min(rate, max(Double(arrivedBytes) / (now - start), rate / 2)) * 0.85
            isSlower = true
        } else if wasLimited, isStarting || waiting < 0.02 {
            rate *= isStarting ? 1.5 : 1.05
        }
        if isSlower { isStarting = false }
        rate = min(max(rate, Self.limits.lowerBound), Self.limits.upperBound)
        // What was already waiting in the network has to drain before it tells anything new.
        (periodStart, arrivedBytes, lostBytes, fastest, wasLimited) = (isSlower ? now + roundTrip / 2 : now, 0, 0, .infinity, false)
    }
}
