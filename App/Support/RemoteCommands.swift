//
//  RemoteCommands.swift
//  媒体按键 / 耳机线控 / 控制中心 暂停、继续、进退
//

import Foundation
import MediaPlayer

@MainActor
struct RemoteCommands {
    static func bind(
        playPause: @escaping () -> Void,
        back: @escaping () -> Void,
        forward: @escaping () -> Void
    ) {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.removeTarget(nil)
        center.playCommand.addTarget { _ in playPause(); return .success }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.removeTarget(nil)
        center.pauseCommand.addTarget { _ in playPause(); return .success }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.addTarget { _ in playPause(); return .success }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.removeTarget(nil)
        center.previousTrackCommand.addTarget { _ in back(); return .success }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.removeTarget(nil)
        center.nextTrackCommand.addTarget { _ in forward(); return .success }

        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = "浮词提词"
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    static func unbind() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
