import Darwin
import Foundation

struct GPUProcessCreator {
    let pid: pid_t
    let name: String?

    init?(_ value: String) {
        guard value.hasPrefix("pid ") else { return nil }
        let fields = value.dropFirst(4).split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        guard let id = fields.first, let pid = pid_t(id.trimmingCharacters(in: .whitespaces)), pid > 0 else { return nil }
        self.pid = pid
        let label = fields.count == 2 ? fields[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        name = label.isEmpty ? nil : label
    }
}

struct MetricProcessName: Sendable {
    let title: String
    let help: String

    init(pid: pid_t, name: String?) {
        let pidLabel = "PID \(pid)"
        guard let name else {
            title = pidLabel
            help = "\(pidLabel)\nmacOS не предоставила название процесса."
            return
        }
        title = name
        help = "\(name) · \(pidLabel)\n\(Self.role(of: name))"
    }

    private static func role(of name: String) -> String {
        let lowercased = name.lowercased()
        switch lowercased {
        case "windowserver":
            return "Собирает окна и интерфейс macOS в изображение на дисплее. Нагрузка может расти при прокрутке, анимациях и работе с несколькими дисплеями."
        case "kernel_task":
            return "Ядро macOS. Управляет памятью, устройствами и системными задачами. Высокая загрузка может быть частью защиты от перегрева."
        case "launchd":
            return "Запускает системные службы и фоновые задачи. Нагрузка может вырасти при входе в систему и запуске приложений."
        case "logd":
            return "Обрабатывает системный журнал. Нагрузка может расти, когда приложения или macOS записывают много событий."
        case "runningboardd":
            return "Следит за состоянием приложений и их фоновой работой. Активен при запуске, переключении и закрытии приложений."
        case "mds", "mds_stores", "mdworker", "mdworker_shared", "corespotlightd":
            return "Обновляет поисковый индекс Spotlight. Нагрузка может расти после обновления macOS или при появлении новых файлов."
        case "fileproviderd", "bird", "cloudd":
            return "Обслуживает облачные данные или файлы. Может нагружаться при скачивании и синхронизации изменений."
        case "photoanalysisd", "mediaanalysisd", "photolibraryd":
            return "Обрабатывает фото и видео для приложений macOS. Может нагружаться после импорта или синхронизации медиатеки."
        case "coreaudiod":
            return "Обрабатывает звук для приложений и устройств. Нагрузка может расти при записи, воспроизведении или обработке звука."
        case "vtdecoderxpcservice", "vtencoderxpcservice":
            return "Декодирует или кодирует видео. Может нагружаться при воспроизведении, видеозвонках и экспорте."
        case "backupd", "backupd-helper":
            return "Обслуживает резервное копирование Time Machine. Нагрузка может расти во время подготовки и записи копии."
        case "com.apple.webkit.webcontent", "safari web content":
            return "Выполняет код и отображает веб-страницы в Safari или других приложениях на WebKit. Нагрузка может расти на страницах с видео и анимацией."
        case "com.apple.webkit.gpu", "safari graphics and media":
            return "Обрабатывает графику и видео для веб-страниц WebKit. Нагрузка может расти при прокрутке, анимации и воспроизведении видео."
        case "com.apple.webkit.networking":
            return "Загружает веб-ресурсы для приложений на WebKit. Нагрузка может расти при скачивании страниц и файлов."
        case "finder":
            return "Управляет окнами папок и рабочим столом. Нагрузка может расти при копировании файлов и создании предпросмотра."
        case "dock":
            return "Управляет Dock, рабочими столами и Mission Control. Может нагружаться во время анимаций и переключения пространств."
        case "sysmond", "activity monitor":
            return "Собирает и показывает статистику системы. Периодически нагружается при обновлении списка процессов и графиков."
        case "alextools":
            return "Утилита строки меню. Обновляет показатели, обрабатывает снимки экрана и обслуживает включённые прокси."
        default:
            if lowercased.hasSuffix("helper (gpu)") {
                return "Графический процесс приложения. Может нагружаться при отображении интерфейса, анимаций и видео."
            }
            if lowercased.hasSuffix("helper (renderer)") {
                return "Отображает вкладку браузера или часть интерфейса приложения. Нагрузка может расти при прокрутке, анимации и выполнении кода страницы."
            }
            return "Для этого процесса нет справочного описания. Значение справа показывает замер использования ресурса."
        }
    }
}

struct MetricProcessNames {
    private struct Identity: Hashable {
        let pid: pid_t
        let generation: UInt64
    }

    private var cache: [Identity: MetricProcessName] = [:]

    mutating func resolve(pid: pid_t, generation: UInt64, reportedName: String?) -> MetricProcessName {
        let key = Identity(pid: pid, generation: generation)
        if let cached = cache[key], reportedName == nil || cached.title == reportedName { return cached }

        let name = reportedName ?? executableName(pid) ?? shortName(pid) ?? kernelName(pid)
        let result = MetricProcessName(pid: pid, name: name)
        if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
        cache[key] = result
        return result
    }

    private func executableName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer).split(separator: "/").last.map(String.init)
    }

    private func shortName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let name = String(cString: buffer)
        return name.isEmpty ? nil : name
    }

    private func kernelName(_ pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, u_int(mib.count), &process, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size else {
            return nil
        }
        let name = withUnsafeBytes(of: &process.kp_proc.p_comm) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return name.isEmpty ? nil : name
    }
}
