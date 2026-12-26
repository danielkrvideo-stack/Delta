import AppKit
import SwiftUI
import WebKit

struct SettingsView: View {
    @ObservedObject private var preferences = BrowserPreferences.shared
    @State private var selectedSection = 0
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Раздел настроек", selection: $selectedSection) {
                Text("Основные").tag(0)
                Text("Внешний вид").tag(1)
                Text("Приватность").tag(2)
                Text("Загрузки").tag(3)
            }
            .pickerStyle(.segmented)
            .padding(18)
            Divider()
            Form {
                switch selectedSection {
                case 0:
                    Section("Основные") {
                        TextField("Домашняя страница", text: $preferences.homepage)
                        Picker("Поисковая система", selection: $preferences.searchEngine) {
                            Text("Google").tag("Google")
                            Text("DuckDuckGo").tag("DuckDuckGo")
                            Text("Bing").tag("Bing")
                        }
                        Toggle("Режим ИИ Google", isOn: $preferences.googleAIMode)
                        Picker("Новая вкладка", selection: $preferences.newTabMode) {
                            Text("Стартовая страница").tag("home")
                            Text("Пустая страница (about)").tag("about")
                        }
                        Picker("При запуске", selection: $preferences.startupMode) {
                            Text("Восстановить вкладки").tag("restore")
                            Text("Открыть стартовую страницу").tag("home")
                            Text("Открыть домашнюю страницу").tag("homepage")
                        }
                        Toggle("Автоматически обновлять Delta в 00:00", isOn: $preferences.automaticUpdates)
                        Text("Если обновление не установлено вручную до полуночи, Delta установит его автоматически, как только появится сеть.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case 1:
                    Section("Внешний вид") {
                        Picker("Тема", selection: $preferences.theme) {
                            Text("Системная").tag("Системная")
                            Text("Светлая").tag("Светлая")
                            Text("Тёмная").tag("Тёмная")
                        }
                        HStack {
                            Text("Масштаб интерфейса")
                            Slider(value: $preferences.zoom, in: 0.8...1.2, step: 0.05)
                            Text("\(Int(preferences.zoom * 100))%").monospacedDigit().frame(width: 42)
                        }
                    }
                case 2:
                    Section("Приватность") {
                        Toggle("Delta Safe Browsing", isOn: $preferences.safeBrowsingEnabled)
                        SecureField("Google Safe Browsing API key", text: $preferences.safeBrowsingAPIKey)
                        Text("Ключ также можно задать через DELTA_SAFE_BROWSING_API_KEY. URL проверяются Google; без ключа защита не блокирует сайты.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Очистить историю посещений") {
                            BrowserStore.sharedClearHistory()
                            message = "История посещений очищена."
                        }
                        Button("Очистить cookies") {
                            clear(types: ["WKWebsiteDataTypeCookies"])
                        }
                        Button("Очистить кэш") {
                            clear(types: ["WKWebsiteDataTypeDiskCache", "WKWebsiteDataTypeMemoryCache"])
                        }
                        Button("Очистить все данные сайтов", role: .destructive) {
                            clear(types: nil)
                        }
                    }
                default:
                    Section("Загрузки") {
                        HStack {
                            Text(preferences.downloadFolder).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Выбрать…") { chooseFolder() }
                        }
                        Button("Открыть папку загрузок") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: preferences.downloadFolder, isDirectory: true))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Spacer(minLength: 0)
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary).padding(.bottom, 10)
            }
        }
    }

    private func clear(types: Set<String>?) {
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let selected = types.map { Set($0) } ?? allTypes
        WKWebsiteDataStore.default().removeData(ofTypes: selected, modifiedSince: .distantPast) {
            message = "Данные сайтов очищены."
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Выбрать"
        if panel.runModal() == .OK, let url = panel.url {
            preferences.downloadFolder = url.path
        }
    }
}

private extension BrowserStore {
    static func sharedClearHistory() {
        NotificationCenter.default.post(name: .deltaClearHistory, object: nil)
    }
}
