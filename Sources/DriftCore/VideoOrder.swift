/// Video takes two ways, and may get lost on one of them. Lets through only frames that can be decoded.
struct VideoOrder {
    enum Step: Equatable { case show, skip, skipAndAsk }

    private var last: [UInt32: UInt32] = [:]
    /// Windows that need a keyframe, and when one was asked for.
    private var asked: [UInt32: Double] = [:]

    mutating func arrived(_ frame: VideoFrame, at now: Double) -> Step {
        let last = last[frame.windowID]
        // It came the slower way.
        if let last, frame.number <= last { return .skip }
        if frame.isKeyframe || last.map({ frame.number == $0 + 1 && asked[frame.windowID] == nil }) ?? false {
            self.last[frame.windowID] = frame.number
            asked[frame.windowID] = nil
            return .show
        }
        if let time = asked[frame.windowID], now - time < 0.5 { return .skip }
        asked[frame.windowID] = now
        return .skipAndAsk
    }
}
