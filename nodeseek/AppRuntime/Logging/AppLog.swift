//
//  AppLog.swift
//  nodeseek
//
//  Created by Codex on 2026/5/2.
//

import Foundation
import OSLog

enum AppLogType: String, CaseIterable {
    case service = "Service"
    case webView = "WebView"
    case postList = "PostList"
    case postDetail = "PostDetail"
    case image = "Image"
    case rendering = "Rendering"
    case account = "Account"
    case autoCheckIn = "AutoCheckIn"
    case runtime = "Runtime"
}

enum AppLogLevel: String {
    case debug
    case info
    case notice
    case warning
    case error
}

enum AppLogFileExportError: LocalizedError {
    case empty

    var errorDescription: String? {
        switch self {
        case .empty:
            return "暂无可导出的监控日志。"
        }
    }
}

struct AppLogFile: Hashable {
    let url: URL
    let displayName: String
    let byteCount: Int

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }
}

enum AppLog {
    nonisolated private static let subsystem = "com.nodeseek.app"
    nonisolated private static let fileWriter = AppLogFileWriter()
    nonisolated private static let loggers: [AppLogType: Logger] = Dictionary(
        uniqueKeysWithValues: AppLogType.allCases.map { type in
            (type, Logger(subsystem: subsystem, category: type.rawValue))
        }
    )

    nonisolated static func debug(_ type: AppLogType, _ message: @autoclosure () -> String) {
        write(.debug, type, message())
    }

    nonisolated static func info(_ type: AppLogType, _ message: @autoclosure () -> String) {
        write(.info, type, message())
    }

    nonisolated static func notice(_ type: AppLogType, _ message: @autoclosure () -> String) {
        write(.notice, type, message())
    }

    nonisolated static func warning(_ type: AppLogType, _ message: @autoclosure () -> String) {
        write(.warning, type, message())
    }

    nonisolated static func error(_ type: AppLogType, _ message: @autoclosure () -> String) {
        // 普通错误走异步：这条链上大多是"网络失败/解析失败"，量大且都在主线程附近，
        // 同步落盘等于把磁盘延迟摊到业务线程上，错误一多就直接表现为卡顿。
        //
        // 真正"进程马上要没了"的那几处（未捕获异常、崩溃回调、看门狗报卡死、
        // 上一次会话异常结束）仍然用 `important(...)` 同步落盘 ——
        // 异步写排在队列里，进程被杀时队列里剩下的正是最该看到的那几行。
        write(.error, type, message())
    }

    nonisolated static func log(_ level: AppLogLevel, _ type: AppLogType, _ message: @autoclosure () -> String) {
        write(level, type, message())
    }

    nonisolated static var fileLogURL: URL {
        fileWriter.logURL()
    }

    nonisolated static func fileLogContent() throws -> String {
        fileWriter.flush()
        return try fileWriter.readContent()
    }

    nonisolated static func exportFileLog() throws -> URL {
        // 读取/导出前先冲刷：除 important 之外所有行都是异步落盘的，
        // 不冲刷就会丢掉用户点"导出"之前最后那一段 —— 而那往往正是出事的那段。
        fileWriter.flush()
        return try fileWriter.exportLogFile()
    }

    nonisolated static func deleteFileLog() throws {
        try fileWriter.deleteLogFile()
    }

    nonisolated static func logFiles() throws -> [AppLogFile] {
        fileWriter.flush()
        return try fileWriter.logFiles()
    }

    nonisolated static func fileLogContent(for file: AppLogFile) throws -> String {
        fileWriter.flush()
        return try fileWriter.readContent(for: file)
    }

    nonisolated static func deleteFileLog(_ file: AppLogFile) throws {
        try fileWriter.deleteLogFile(file)
    }

    nonisolated static func deleteAllFileLogs() throws {
        try fileWriter.deleteAllLogFiles()
    }

    nonisolated static func exportFileLog(_ file: AppLogFile) throws -> URL {
        fileWriter.flush()
        return try fileWriter.exportLogFile(file)
    }

    nonisolated static func exportAllFileLogs() throws -> [URL] {
        fileWriter.flush()
        return try fileWriter.exportAllLogFiles()
    }

    nonisolated static func flushFileLogs() {
        fileWriter.flush()
    }

    nonisolated static func elapsedMilliseconds(since startDate: Date) -> Int {
        max(0, Int(Date().timeIntervalSince(startDate) * 1_000))
    }

    #if DEBUG
    nonisolated static func setFileLogDirectoryForTesting(_ directory: URL?) {
        fileWriter.setDirectoryOverride(directory)
    }

    nonisolated static func flushFileLogsForTesting() {
        fileWriter.flush()
    }
    #endif

    nonisolated static func important(_ level: AppLogLevel, _ type: AppLogType, _ message: @autoclosure () -> String) {
        let text = message()
        MainThreadPhaseRecorder.shared.record("[\(type.rawValue)] \(text)")
        let stampedMessage = "\(messageTimestamp()) \(text)"
        let logger = loggers[type] ?? Logger(subsystem: subsystem, category: type.rawValue)
        switch level {
        case .debug:
            logger.debug("\(stampedMessage, privacy: .public)")
        case .info:
            logger.info("\(stampedMessage, privacy: .public)")
        case .notice:
            logger.notice("\(stampedMessage, privacy: .public)")
        case .warning:
            logger.warning("\(stampedMessage, privacy: .public)")
        case .error:
            logger.error("\(stampedMessage, privacy: .public)")
        }
        fileWriter.writeImmediately(level: level, type: type, message: stampedMessage)
    }

    nonisolated private static func write(_ level: AppLogLevel, _ type: AppLogType, _ message: String) {
        MainThreadPhaseRecorder.shared.record("[\(type.rawValue)] \(message)")
        let stampedMessage = "\(messageTimestamp()) \(message)"
        let logger = loggers[type] ?? Logger(subsystem: subsystem, category: type.rawValue)
        switch level {
        case .debug:
            logger.debug("\(stampedMessage, privacy: .public)")
        case .info:
            logger.info("\(stampedMessage, privacy: .public)")
        case .notice:
            logger.notice("\(stampedMessage, privacy: .public)")
        case .warning:
            logger.warning("\(stampedMessage, privacy: .public)")
        case .error:
            logger.error("\(stampedMessage, privacy: .public)")
        }
        fileWriter.write(level: level, type: type, message: stampedMessage)
    }

    nonisolated static func installUncaughtExceptionHandler() {
        NSSetUncaughtExceptionHandler(nodeSeekUncaughtExceptionHandler)
    }

    /// 日志写入是热路径（解码一次请求就有 2~4 行），格式化器必须复用。
    /// 每次调用新建 DateFormatter 会在这条路径上产生可观的分配开销。
    nonisolated private static let messageTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS ZZZZZ"
        return formatter
    }()

    nonisolated private static func messageTimestamp() -> String {
        "[\(messageTimestampFormatter.string(from: Date()))]"
    }
}

private let nodeSeekUncaughtExceptionHandler: @convention(c) (NSException) -> Void = { exception in
    let stack = exception.callStackSymbols.prefix(12).joined(separator: " | ")
    AppLog.important(.error, .runtime, "未捕获异常: name=\(exception.name.rawValue), reason=\(exception.reason ?? "无"), stack=\(stack)")
}

private final class AppLogFileWriter: @unchecked Sendable {
    private static let legacyFileName = "nodeseek.log"
    private static let segmentPrefix = "nodeseek-monitor-"
    private static let crashPrefix = "nodeseek-crash-"
    private static let segmentSuffix = ".log"

    private let queue = DispatchQueue(label: "com.nodeseek.app.log.file")
    nonisolated(unsafe) private var directoryOverride: URL?

    nonisolated func write(level: AppLogLevel, type: AppLogType, message: String) {
        guard NodeSeekDebugConfig.enableFileLogging else { return }
        queue.async {
            self.append(level: level, type: type, message: message)
        }
    }

    nonisolated func writeImmediately(level: AppLogLevel, type: AppLogType, message: String) {
        guard NodeSeekDebugConfig.enableFileLogging else { return }
        queue.sync {
            self.append(level: level, type: type, message: message)
        }
    }

    nonisolated func logURL() -> URL {
        queue.sync {
            Self.logURL(in: directoryOverride ?? Self.defaultDirectory(), date: Date())
        }
    }

    nonisolated func readContent() throws -> String {
        try queue.sync {
            let files = try self.files(in: self.directoryOverride ?? Self.defaultDirectory())
            return try files.reversed().map { try String(contentsOf: $0.url, encoding: .utf8) }.joined(separator: "\n")
        }
    }

    nonisolated func deleteLogFile() throws {
        try deleteAllLogFiles()
    }

    nonisolated func exportLogFile() throws -> URL {
        try queue.sync {
            let files = try self.files(in: self.directoryOverride ?? Self.defaultDirectory())
            guard files.isEmpty == false else { throw AppLogFileExportError.empty }
            let content = try files.reversed().reduce(into: Data()) { partialResult, file in
                partialResult.append(try Data(contentsOf: file.url))
            }
            guard content.isEmpty == false else { throw AppLogFileExportError.empty }
            let timestamp = Int(Date().timeIntervalSince1970)
            let exportURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("nodeseek-monitor-\(timestamp).log")
            try content.write(to: exportURL, options: .atomic)
            return exportURL
        }
    }

    nonisolated func logFiles() throws -> [AppLogFile] {
        try queue.sync {
            try self.files(in: self.directoryOverride ?? Self.defaultDirectory())
        }
    }

    nonisolated func readContent(for file: AppLogFile) throws -> String {
        try queue.sync {
            let directory = self.directoryOverride ?? Self.defaultDirectory()
            guard self.isManaged(file.url, in: directory) else {
                throw CocoaError(.fileNoSuchFile)
            }
            guard FileManager.default.fileExists(atPath: file.url.path) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let data = try Data(contentsOf: file.url, options: [.mappedIfSafe])
            return String(decoding: data, as: UTF8.self)
        }
    }

    nonisolated func deleteLogFile(_ file: AppLogFile) throws {
        try queue.sync {
            let directory = self.directoryOverride ?? Self.defaultDirectory()
            guard self.isManaged(file.url, in: directory) else { return }
            // 正在写的这个文件被删掉之后，句柄还会往已解链的 inode 里写，
            // 日志就再也看不见了 —— 先关掉，下一行 append() 会自己重开。
            self.closeActiveHandle()
            try FileManager.default.removeItem(at: file.url)
        }
    }

    nonisolated func deleteAllLogFiles() throws {
        try queue.sync {
            self.closeActiveHandle()
            try self.deleteAllLogFiles(in: self.directoryOverride ?? Self.defaultDirectory())
        }
    }

    nonisolated func exportLogFile(_ file: AppLogFile) throws -> URL {
        try queue.sync {
            let directory = self.directoryOverride ?? Self.defaultDirectory()
            guard self.isManaged(file.url, in: directory) else {
                throw AppLogFileExportError.empty
            }
            return try self.copyForExport(file.url)
        }
    }

    nonisolated func exportAllLogFiles() throws -> [URL] {
        try queue.sync {
            let files = try self.files(in: self.directoryOverride ?? Self.defaultDirectory())
            guard files.isEmpty == false else { throw AppLogFileExportError.empty }
            return try files.map { try self.copyForExport($0.url) }
        }
    }

    #if DEBUG
    nonisolated func setDirectoryOverride(_ directory: URL?) {
        queue.sync {
            // 换目录时必须把手上的句柄关掉，否则后续行还会写进旧目录那个文件里。
            closeActiveHandle()
            directoryOverride = directory
        }
    }
    #endif

    nonisolated func flush() {
        queue.sync {}
    }

    /// 当前打开的日志分段。只有 `append()` / `openSegment()` / `closeActiveHandle()`
    /// 会碰这三个字段，而它们都跑在同一把串行 `queue` 上，所以不需要额外加锁。
    private var activeHandle: FileHandle?
    private var activeSegment: String?
    private var activeDirectoryPath: String?

    private func append(level: AppLogLevel, type: AppLogType, message: String) {
        let directory = directoryOverride ?? Self.defaultDirectory()
        let now = Date()
        let segment = Self.segmentDateString(for: now)
        let data = Data(
            "\(Self.timestamp()) [\(level.rawValue)] [\(type.rawValue)] \(message)\n".utf8
        )

        // 分段没变就接着用同一个句柄：一行日志从 5 次系统调用（stat+open+seek+write+close）
        // 降到 1 次。`important(...)` 那条同步落盘的路径直接把收益摊到调用线程上，
        // 异步路径也让串行队列更快排空。
        if activeHandle == nil || activeSegment != segment || activeDirectoryPath != directory.path {
            do {
                try openSegment(segment, in: directory)
            } catch {
                Logger(subsystem: "com.nodeseek.app", category: "Logging")
                    .error("日志分段打开失败: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
        guard let handle = activeHandle else { return }

        do {
            try handle.write(contentsOf: data)
        } catch {
            // 句柄失效（用户在设置里删了日志文件、或系统回收）：重开一次再写，别丢这一行。
            closeActiveHandle()
            do {
                try openSegment(segment, in: directory)
                try activeHandle?.write(contentsOf: data)
            } catch {
                Logger(subsystem: "com.nodeseek.app", category: "Logging")
                    .error("文件日志写入失败: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func openSegment(_ segment: String, in directory: URL) throws {
        closeActiveHandle()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let logURL = directory.appendingPathComponent("\(Self.segmentPrefix)\(segment)\(Self.segmentSuffix)")
        if FileManager.default.fileExists(atPath: logURL.path) == false {
            // 先建空文件：FileHandle 只能打开已存在的文件。
            try Data().write(to: logURL)
        }
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()
        activeHandle = handle
        activeSegment = segment
        activeDirectoryPath = directory.path
    }

    private func closeActiveHandle() {
        try? activeHandle?.close()
        activeHandle = nil
        activeSegment = nil
        activeDirectoryPath = nil
    }

    private func files(in directory: URL) throws -> [AppLogFile] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        return urls.compactMap { url in
            guard Self.isLogFileName(url.lastPathComponent) else { return nil }
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return AppLogFile(
                    url: url,
                    displayName: Self.displayName(for: url.lastPathComponent, fallbackDate: values.contentModificationDate),
                    byteCount: values.fileSize ?? 0
                )
            } catch {
                Logger(subsystem: "com.nodeseek.app", category: "Logging")
                    .warning("读取日志文件属性失败，跳过该文件: \(url.lastPathComponent, privacy: .public)")
                return nil
            }
        }.sorted { lhs, rhs in
            lhs.url.lastPathComponent > rhs.url.lastPathComponent
        }
    }

    private func deleteAllLogFiles(in directory: URL) throws {
        for file in try files(in: directory) {
            guard FileManager.default.fileExists(atPath: file.url.path) else { continue }
            try FileManager.default.removeItem(at: file.url)
        }
    }

    private func isManaged(_ url: URL, in directory: URL) -> Bool {
        let managedURL = url.standardizedFileURL
        let managedDirectory = directory.standardizedFileURL
        return managedURL.deletingLastPathComponent() == managedDirectory
            && Self.isLogFileName(managedURL.lastPathComponent)
    }

    private func copyForExport(_ sourceURL: URL) throws -> URL {
        let exportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodeseek-\(sourceURL.lastPathComponent)")
        try? FileManager.default.removeItem(at: exportURL)
        try FileManager.default.copyItem(at: sourceURL, to: exportURL)
        return exportURL
    }

    nonisolated private static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
    }

    nonisolated private static func logURL(in directory: URL, date: Date) -> URL {
        directory.appendingPathComponent("\(segmentPrefix)\(segmentDateString(for: date))\(segmentSuffix)")
    }

    private static func isLogFileName(_ fileName: String) -> Bool {
        fileName == legacyFileName
            || (fileName.hasPrefix(segmentPrefix) && fileName.hasSuffix(segmentSuffix))
            || (fileName.hasPrefix(crashPrefix) && fileName.hasSuffix(segmentSuffix))
    }

    // 分段名每行日志都要算一次，所以和 timestampFormatter 一样复用同一套对象：
    // 只在串行 queue 上访问，每次新建 Calendar + DateFormatter 是白扔两次分配。
    nonisolated(unsafe) private static let segmentCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    nonisolated(unsafe) private static let segmentFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return formatter
    }()

    private static func segmentDateString(for date: Date) -> String {
        let components = segmentCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let minute = (components.minute ?? 0) / 10 * 10
        let normalized = segmentCalendar.date(from: DateComponents(
            year: components.year,
            month: components.month,
            day: components.day,
            hour: components.hour,
            minute: minute
        )) ?? date
        return segmentFormatter.string(from: normalized)
    }

    private static func displayName(for fileName: String, fallbackDate: Date?) -> String {
        guard fileName != legacyFileName else { return "历史累计日志" }
        if fileName.hasPrefix(crashPrefix) {
            let rawValue = fileName
                .replacingOccurrences(of: crashPrefix, with: "")
                .replacingOccurrences(of: segmentSuffix, with: "")
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = .current
            parser.dateFormat = "yyyyMMdd-HHmmss"
            if let date = parser.date(from: rawValue) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.timeZone = .current
                formatter.dateFormat = "MM月dd日 HH:mm:ss"
                return "崩溃报告 \(formatter.string(from: date))"
            }
            return "崩溃报告"
        }
        let rawValue = fileName
            .replacingOccurrences(of: segmentPrefix, with: "")
            .replacingOccurrences(of: segmentSuffix, with: "")
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = .current
        parser.dateFormat = "yyyyMMdd-HHmm"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "MM月dd日 HH:mm"
        if let date = parser.date(from: rawValue) {
            return "\(formatter.string(from: date)) - \(formatter.string(from: date.addingTimeInterval(600)))"
        }
        if let fallbackDate {
            return formatter.string(from: fallbackDate)
        }
        return fileName
    }

    // Only reached from append(), which runs on the serial `queue`, so the shared
    // formatter has no concurrent access and stops one allocation per log line.
    nonisolated(unsafe) private static let timestampFormatter = ISO8601DateFormatter()

    private static func timestamp() -> String {
        timestampFormatter.string(from: Date())
    }
}

final class AppRuntimeMonitor {
    static let shared = AppRuntimeMonitor()

    private enum StorageKey {
        static let sessionOpen = "nodeSeekMonitor.sessionOpen"
        static let sceneState = "nodeSeekMonitor.sceneState"
        static let lastHeartbeat = "nodeSeekMonitor.lastHeartbeat"
    }

    private let defaults = UserDefaults.standard
    private let stateQueue = DispatchQueue(label: "com.nodeseek.app.runtime-monitor")
    private var watchdogTimer: DispatchSourceTimer?
    private var isSceneActive = false
    private var lastMainThreadHeartbeat = Date()
    private var didReportCurrentStall = false
    private var reportedStallAt: Date?

    private init() {}

    func applicationDidLaunch() {
        guard NodeSeekDebugConfig.enableFileLogging else { return }
        let wasForeground = defaults.bool(forKey: StorageKey.sessionOpen)
            && defaults.string(forKey: StorageKey.sceneState) == "active"
        if wasForeground {
            let timestamp = defaults.object(forKey: StorageKey.lastHeartbeat) as? Date
            AppLog.important(.error, .runtime, "检测到上一次前台会话异常结束，最后心跳=\(timestamp?.description ?? "未知")")
        }
        defaults.set(true, forKey: StorageKey.sessionOpen)
        defaults.set("launching", forKey: StorageKey.sceneState)
        defaults.set(Date(), forKey: StorageKey.lastHeartbeat)
        AppLog.important(.notice, .runtime, "监控会话启动")
    }

    func monitoringSettingDidChange(isEnabled: Bool) {
        if isEnabled {
            applicationDidLaunch()
            sceneDidBecomeActive()
        } else {
            markSessionClosed(reason: "用户关闭监控")
        }
    }

    func sceneDidBecomeActive() {
        guard NodeSeekDebugConfig.enableFileLogging else { return }
        stateQueue.async {
            self.isSceneActive = true
            self.lastMainThreadHeartbeat = Date()
            self.didReportCurrentStall = false
        }
        defaults.set(true, forKey: StorageKey.sessionOpen)
        defaults.set("active", forKey: StorageKey.sceneState)
        defaults.set(Date(), forKey: StorageKey.lastHeartbeat)
        AppLog.important(.notice, .runtime, "场景进入活跃状态")
        startWatchdogIfNeeded()
    }

    func sceneWillResignActive() {
        updateSceneState("inactive", message: "场景即将失去活跃状态")
    }

    func sceneDidEnterBackground() {
        updateSceneState("background", message: "场景进入后台")
    }

    func sceneDidDisconnect() {
        updateSceneState("disconnected", message: "场景断开")
    }

    func applicationWillTerminate() {
        markSessionClosed(reason: "应用正常终止")
    }

    private func updateSceneState(_ state: String, message: String) {
        guard NodeSeekDebugConfig.enableFileLogging else { return }
        stateQueue.async { self.isSceneActive = false }
        defaults.set(state, forKey: StorageKey.sceneState)
        defaults.set(Date(), forKey: StorageKey.lastHeartbeat)
        AppLog.important(.notice, .runtime, message)
    }

    private func markSessionClosed(reason: String) {
        stateQueue.async { self.isSceneActive = false }
        defaults.set(false, forKey: StorageKey.sessionOpen)
        defaults.set("closed", forKey: StorageKey.sceneState)
        AppLog.important(.notice, .runtime, reason)
        AppLog.flushFileLogs()
    }

    private func startWatchdogIfNeeded() {
        stateQueue.async {
            guard self.watchdogTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.stateQueue)
            timer.schedule(deadline: .now() + 3, repeating: 3)
            timer.setEventHandler { [weak self] in
                self?.scheduleMainThreadHeartbeat()
            }
            self.watchdogTimer = timer
            timer.resume()
        }
    }

    private func scheduleMainThreadHeartbeat() {
        let scheduledAt = Date()
        DispatchQueue.main.async { [weak self] in
            self?.acceptMainThreadHeartbeat(at: scheduledAt)
        }
        stateQueue.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.reportStallIfNeeded(scheduledAt: scheduledAt)
        }
    }

    private func acceptMainThreadHeartbeat(at date: Date) {
        stateQueue.async {
            if self.didReportCurrentStall, let reportedAt = self.reportedStallAt {
                let heldMs = Int(Date().timeIntervalSince(reportedAt) * 1000)
                AppLog.important(
                    .error,
                    .runtime,
                    "卡死已恢复: 从报卡死到主线程重新跑起来 \(heldMs)ms，期间最后阶段=\(MainThreadPhaseRecorder.shared.describe)"
                )
            }
            self.lastMainThreadHeartbeat = date
            self.didReportCurrentStall = false
            self.reportedStallAt = nil
        }
        defaults.set(date, forKey: StorageKey.lastHeartbeat)
    }

    private func reportStallIfNeeded(scheduledAt: Date) {
        guard isSceneActive,
              lastMainThreadHeartbeat < scheduledAt else {
            return
        }
        // 第一次报"5 秒无响应"，之后每 30 秒再报一次"仍然卡着"。
        // 只报一次分不清是抖一下，还是像上一份日志那样一直卡到进程被系统杀掉。
        if didReportCurrentStall {
            guard let reportedAt = reportedStallAt,
                  Date().timeIntervalSince(reportedAt) >= 30 else { return }
            AppLog.important(
                .error,
                .runtime,
                "主线程仍未响应，距最后心跳约 \(Int(Date().timeIntervalSince(lastMainThreadHeartbeat))) 秒，"
                    + "最后阶段=\(MainThreadPhaseRecorder.shared.describe)"
            )
            reportedStallAt = Date()
            return
        }
        didReportCurrentStall = true
        reportedStallAt = Date()
        let stack = AppCrashReporter.liveMainThreadStack() ?? "取不到"
        AppLog.important(
            .error,
            .runtime,
            "主线程超过 5 秒未响应，可能发生卡死。最后阶段=\(MainThreadPhaseRecorder.shared.describe)"
        )
        AppLog.important(.error, .runtime, "卡死现场主线程堆栈: \(stack)")
    }
}