/// Which key takes the black screen away.
public enum CurtainRules {
    /// On every event the agent replays, so an Esc from the client isn't taken for one pressed on this Mac.
    public static let replayedTag: Int64 = 0x4472_6966

    public static func isWayOut(keyCode: Int64, tag: Int64) -> Bool { keyCode == 53 && tag != replayedTag }

    /// How long an Esc holds for a client that comes back by itself. Whoever pressed it may have left since, and the screen would be on show.
    public static let escapeLasts = Duration.seconds(4 * 3600)

    public static func holds(escapeFor time: Duration, lasts: Duration = escapeLasts) -> Bool { time < lasts }
}
