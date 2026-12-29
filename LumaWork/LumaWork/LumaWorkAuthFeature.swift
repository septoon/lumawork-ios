import Foundation
import Observation
import Security
import SwiftUI

struct AppUser: Codable, Hashable {
    var id: String
    var email: String
    var role: String
    var adminPermissions: [String]?
    var avatarUrl: String?
    var profile: UserProfileData?
}

enum AdminPermission: String, CaseIterable, Codable, Hashable, Identifiable {
    case manageCalls = "calls.manage"
    case viewOverview = "overview.view"
    case viewAuditLog = "audit.view"
    case viewGsmTemplate = "gsmTemplate.view"
    case replaceGsmTemplate = "gsmTemplate.replace"
    case viewUsers = "users.view"
    case notifyUsers = "users.notify"
    case editUsers = "users.edit"
    case revokeUserSessions = "users.sessions"
    case sendUserReports = "users.reports"
    case blockUsers = "users.block"
    case manageUserPermissions = "users.permissions"
    case deleteUsers = "users.delete"
    case viewImages = "images.view"
    case createImages = "images.create"
    case editImages = "images.edit"
    case deleteImages = "images.delete"
    case viewFeedback = "feedback.view"
    case manageFeedback = "feedback.manage"
    case viewAppAccess = "appAccess.view"
    case manageAppAccess = "appAccess.manage"
    case viewAssistant = "assistant.view"
    case manageAssistant = "assistant.manage"
    case viewSite = "site.view"
    case manageSite = "site.manage"
    case viewEngineerFiles = "engineerFiles.view"
    case manageEngineerFiles = "engineerFiles.manage"
    case viewEvotorDrivers = "evotorDrivers.view"
    case manageEvotorDrivers = "evotorDrivers.manage"
    case viewNews = "news.view"
    case editNews = "news.edit"
    case publishNews = "news.publish"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .viewOverview: "Сводка админки"
        case .viewAuditLog: "Журнал действий"
        case .manageCalls: "Настройка звонков"
        case .viewGsmTemplate: "Просмотр шаблона ГСМ"
        case .replaceGsmTemplate: "Замена шаблона ГСМ"
        case .viewUsers: "Просмотр пользователей"
        case .notifyUsers: "Письма пользователям"
        case .editUsers: "Изменение почты"
        case .revokeUserSessions: "Завершение сессий"
        case .sendUserReports: "Отправка ГСМ-отчётов"
        case .blockUsers: "Блокировка пользователей"
        case .manageUserPermissions: "Роли и права"
        case .deleteUsers: "Удаление пользователей"
        case .viewImages: "Просмотр изображений"
        case .createImages: "Добавление изображений"
        case .editImages: "Замена и переменные"
        case .deleteImages: "Удаление изображений"
        case .viewFeedback: "Просмотр обратной связи"
        case .manageFeedback: "Обработка обратной связи"
        case .viewAppAccess: "Просмотр доступа к приложению"
        case .manageAppAccess: "Управление доступом к приложению"
        case .viewAssistant: "Статистика ИИ"
        case .manageAssistant: "Настройки и лимиты ИИ"
        case .viewSite: "Просмотр сайта"
        case .manageSite: "Управление сайтом"
        case .viewEngineerFiles: "Просмотр файлов Инженера"
        case .manageEngineerFiles: "Управление файлами Инженера"
        case .viewEvotorDrivers: "Просмотр драйверов Эвотор"
        case .manageEvotorDrivers: "Изменение ссылок драйверов Эвотор"
        case .viewNews: "Просмотр новостей"
        case .editNews: "Редактирование черновиков"
        case .publishNews: "Публикация новостей"
        }
    }

    var detail: String {
        switch self {
        case .viewOverview: "Состояние API, БД и файлового хранилища"
        case .viewAuditLog: "История изменений пользователей и изображений"
        case .manageCalls: "Редактирование и применение шаблонов звонков"
        case .viewGsmTemplate: "Просмотр и скачивание шаблона ГСМ-отчёта"
        case .replaceGsmTemplate: "Проверка и установка нового XLTX-шаблона"
        case .viewUsers: "Список и карточки пользователей"
        case .notifyUsers: "Коды входа и письма об обновлении приложения"
        case .editUsers: "Смена почты аккаунта с отзывом старых сессий"
        case .revokeUserSessions: "Выход пользователя на всех устройствах и отзыв подключений"
        case .sendUserReports: "Формирование и отправка отчёта на почту пользователя"
        case .blockUsers: "Временная блокировка и разблокировка"
        case .manageUserPermissions: "Назначение администраторов и разрешений"
        case .deleteUsers: "Полное удаление аккаунта и связанных данных"
        case .viewImages: "Единый каталог файлов и привязок"
        case .createImages: "Новые позиции авто и терминалов"
        case .editImages: "Загрузка, замена и редактирование метаданных"
        case .deleteImages: "Удаление файлов с проверкой связей"
        case .viewFeedback: "Сообщения пользователей, снимки и данные устройства"
        case .manageFeedback: "Статусы, приоритеты, заметки и повтор отправки письма"
        case .viewAppAccess: "Настройки видимости рейтинга"
        case .manageAppAccess: "Рейтинг для всех, платформ и отдельных пользователей"
        case .viewAssistant: "Расходы, токены, модели и статистика пользователей"
        case .manageAssistant: "Системный промпт, словарь и ограничения пользователей"
        case .viewSite: "Состояние, тексты и галерея app.lumastack.ru"
        case .manageSite: "Доступность, тексты, скриншоты и их порядок"
        case .viewEngineerFiles: "Wiki snapshots, IPA-релизы и source.json"
        case .manageEngineerFiles: "Загрузка, замена, переименование, удаление и редактор source.json"
        case .viewEvotorDrivers: "Просмотр общих ссылок Aisino и PAX"
        case .manageEvotorDrivers: "Добавление и редактирование общих ссылок драйверов"
        case .viewNews: "Черновики и опубликованные записи"
        case .editNews: "Создание черновиков, правка текста и обложки"
        case .publishNews: "Подтверждение и снятие с публикации"
        }
    }

    var group: AdminPermissionGroup {
        switch self {
        case .manageCalls, .viewOverview, .viewAuditLog, .viewGsmTemplate, .replaceGsmTemplate: .overview
        case .viewUsers, .notifyUsers, .editUsers, .revokeUserSessions, .sendUserReports, .blockUsers, .manageUserPermissions, .deleteUsers: .users
        case .viewImages, .createImages, .editImages, .deleteImages: .images
        case .viewFeedback, .manageFeedback: .feedback
        case .viewAppAccess, .manageAppAccess: .appAccess
        case .viewAssistant, .manageAssistant: .assistant
        case .viewSite, .manageSite: .site
        case .viewEngineerFiles, .manageEngineerFiles: .engineerFiles
        case .viewEvotorDrivers, .manageEvotorDrivers: .evotorDrivers
        case .viewNews, .editNews, .publishNews: .news
        }
    }
}

enum AdminPermissionGroup: String, CaseIterable, Identifiable {
    case overview
    case users
    case images
    case feedback
    case assistant
    case appAccess
    case site
    case engineerFiles
    case evotorDrivers
    case news

    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: "Контроль"
        case .users: "Пользователи"
        case .images: "Изображения"
        case .feedback: "Обратная связь"
        case .appAccess: "Доступ к приложению"
        case .assistant: "ИИ-помощник"
        case .site: "Сайт"
        case .engineerFiles: "Файлы Инженера"
        case .evotorDrivers: "Драйвер Эвотор"
        case .news: "Новости"
        }
    }
}

extension AppUser {
    var isAdminRole: Bool {
        ["admin", "administrator", "superadmin", "owner"].contains(role.lowercased())
    }

    var adminPermissionSet: Set<AdminPermission> {
        guard isAdminRole else { return [] }
        guard let adminPermissions else {
            // Backward compatibility for a Keychain session saved before granular permissions existed.
            return Set(AdminPermission.allCases.filter { !$0.rawValue.hasPrefix("news.") && $0 != .manageCalls })
        }
        return Set(adminPermissions.compactMap(AdminPermission.init(rawValue:)))
    }

    func can(_ permission: AdminPermission) -> Bool {
        let permissions = adminPermissionSet
        if permission == .viewNews, permissions.contains(.editNews) || permissions.contains(.publishNews) { return true }
        return permissions.contains(permission)
    }

    var canAccessAdminPanel: Bool {
        !adminPermissionSet.isEmpty
    }
}

struct UserProfileData: Codable, Hashable {
    var firstName: String?
    var lastName: String?
    var middleName: String?
    var jobTitle: String?
    var departmentTitle: String?
    var departmentGroup: String?
    var personnelNumber: String?
    var city: String?
    var personalPhone: String?
    var workEmail: String?
    var vehicleModel: String?
    var vehiclePlate: String?
    var vehicleVin: String?
    var vehicleSts: String?
    var vehiclePts: String?
    var vehicleColor: String?
    var engineVolumeCm3: String?
    var enginePowerHp: String?
    var initialMileageKm: String?
    var routeWarehouseAddress: String?
    var routeHomeAddress: String?
    var routeWarehouseHomeRoundTripKm: String?
    var routeHomeToWarehouseKm: String?
    var routeWarehouseToHomeKm: String?
    var routeEstimateNonWorkingMileage: Bool?

    init(
        firstName: String? = nil,
        lastName: String? = nil,
        middleName: String? = nil,
        jobTitle: String? = nil,
        departmentTitle: String? = nil,
        departmentGroup: String? = nil,
        personnelNumber: String? = nil,
        city: String? = nil,
        personalPhone: String? = nil,
        workEmail: String? = nil,
        vehicleModel: String? = nil,
        vehiclePlate: String? = nil,
        vehicleVin: String? = nil,
        vehicleSts: String? = nil,
        vehiclePts: String? = nil,
        vehicleColor: String? = nil,
        engineVolumeCm3: String? = nil,
        enginePowerHp: String? = nil,
        initialMileageKm: String? = nil,
        routeWarehouseAddress: String? = nil,
        routeHomeAddress: String? = nil,
        routeWarehouseHomeRoundTripKm: String? = nil,
        routeHomeToWarehouseKm: String? = nil,
        routeWarehouseToHomeKm: String? = nil,
        routeEstimateNonWorkingMileage: Bool? = nil
    ) {
        self.firstName = firstName
        self.lastName = lastName
        self.middleName = middleName
        self.jobTitle = jobTitle
        self.departmentTitle = departmentTitle
        self.departmentGroup = departmentGroup
        self.personnelNumber = personnelNumber
        self.city = city
        self.personalPhone = personalPhone
        self.workEmail = workEmail
        self.vehicleModel = vehicleModel
        self.vehiclePlate = vehiclePlate
        self.vehicleVin = vehicleVin
        self.vehicleSts = vehicleSts
        self.vehiclePts = vehiclePts
        self.vehicleColor = vehicleColor
        self.engineVolumeCm3 = engineVolumeCm3
        self.enginePowerHp = enginePowerHp
        self.initialMileageKm = initialMileageKm
        self.routeWarehouseAddress = routeWarehouseAddress
        self.routeHomeAddress = routeHomeAddress
        self.routeWarehouseHomeRoundTripKm = routeWarehouseHomeRoundTripKm
        self.routeHomeToWarehouseKm = routeHomeToWarehouseKm
        self.routeWarehouseToHomeKm = routeWarehouseToHomeKm
        self.routeEstimateNonWorkingMileage = routeEstimateNonWorkingMileage
    }

    static let empty = UserProfileData()

    var fullName: String? {
        [lastName, firstName]
            .compactMap(Self.clean)
            .joined(separator: " ")
            .nilIfBlank
    }

    var shortDisplayName: String? {
        Self.clean(firstName) ?? fullName
    }

    var requestBody: [String: String] {
        [
            "firstName": firstName,
            "lastName": lastName,
            "middleName": middleName,
            "jobTitle": jobTitle,
            "departmentTitle": departmentTitle,
            "departmentGroup": departmentGroup,
            "personnelNumber": personnelNumber,
            "city": city,
            "personalPhone": personalPhone,
            "workEmail": workEmail,
            "vehicleModel": vehicleModel,
            "vehiclePlate": vehiclePlate,
            "vehicleVin": vehicleVin,
            "vehicleSts": vehicleSts,
            "vehiclePts": vehiclePts,
            "vehicleColor": vehicleColor,
            "engineVolumeCm3": engineVolumeCm3,
            "enginePowerHp": enginePowerHp,
            "initialMileageKm": initialMileageKm
        ].mapValues { $0?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    nonisolated static func clean(_ value: String?) -> String? {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
    }
}

struct AppSession: Codable, Hashable {
    var token: String
    var user: AppUser
}

struct LumaWorkAuthAPI {
    private let baseURL: URL
    private let session: URLSession

    init(config: AppConfig) {
        self.baseURL = AppConfig.configuredURL(config.lumaWorkAPIOrigin)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: configuration)
    }

    func requestCode(email: String) async throws {
        let _: EmptyResponse = try await request(
            path: "/auth/request-code",
            method: "POST",
            body: ["email": email]
        )
    }

    func verifyCode(email: String, code: String) async throws -> AppSession {
        try await request(
            path: "/auth/verify-code",
            method: "POST",
            body: ["email": email, "code": code]
        )
    }

    func currentUser(token: String) async throws -> AppUser {
        let response: CurrentUserResponse = try await request(
            path: "/me",
            token: token,
            timeoutInterval: 8,
            maxAttempts: 1
        )
        return response.user
    }

    func logout(token: String) async throws {
        let _: EmptyResponse = try await request(
            path: "/auth/logout",
            method: "POST",
            token: token
        )
    }

    func deleteAccount(token: String, confirmationEmail: String) async throws {
        let _: EmptyResponse = try await request(
            path: "/api/v2/account/delete", method: "POST",
            body: ["confirmationEmail": confirmationEmail], token: token,
            maxAttempts: 1, expectedStatus: 204
        )
    }

    func uploadAvatar(token: String, imageData: Data, mimeType: String) async throws -> AppUser {
        let response: CurrentUserResponse = try await request(
            path: "/api/v2/profile/avatar",
            method: "POST",
            body: [
                "imageBase64": imageData.base64EncodedString(),
                "mimeType": mimeType
            ],
            token: token
        )
        return response.user
    }

    func deleteAvatar(token: String) async throws -> AppUser {
        let response: CurrentUserResponse = try await request(
            path: "/api/v2/profile/avatar",
            method: "DELETE",
            token: token
        )
        return response.user
    }

    func saveProfile(token: String, profile: UserProfileData, routeSettingsChanges: [String: String] = [:]) async throws -> AppUser {
        let body = profile.requestBody.merging(routeSettingsChanges) { _, changedValue in changedValue }
        let response: CurrentUserResponse = try await request(
            path: "/api/v2/profile",
            method: "PUT",
            body: body,
            token: token
        )
        return response.user
    }

    func syncRouteAddresses(token: String, simpleOneAuth: String?) async throws -> AppUser {
        let response: CurrentUserResponse = try await request(
            path: "/api/v2/profile/route-addresses/sync", method: "POST", token: token,
            extraHeaders: simpleOneAuth.map { ["X-SimpleOne-Auth": $0] } ?? [:]
        )
        return response.user
    }

    private func request<Response: Decodable>(
        path: String,
        method: String = "GET",
        body: [String: String]? = nil,
        token: String? = nil,
        timeoutInterval: TimeInterval = 45,
        maxAttempts: Int = 2,
        extraHeaders: [String: String] = [:],
        expectedStatus: Int? = nil
    ) async throws -> Response {
        var request = URLRequest(url: baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))))
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        AppBuildIdentity.apply(to: &request)
        if path == "/me" || path == "/auth/verify-code" {
            AppDeviceIdentity.apply(to: &request)
        }

        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let urlResponse: URLResponse
        do {
            NetworkDiagnostics.logRequest(request, body: body, operation: .authentication)
            (data, urlResponse) = try await dataWithRetry(
                for: request,
                maxAttempts: maxAttempts
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            NetworkDiagnostics.logError(url: request.url ?? baseURL, method: method, error: error, operation: .authentication)
            switch AppErrorPresentation.classification(for: error) {
            case .cancellation:
                throw CancellationError()
            case .network:
                throw error
            case .domain:
                throw AppServiceError.message(Self.connectionErrorMessage(from: error))
            }
        }

        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw AppServiceError.message("Сервер авторизации вернул неизвестный ответ.")
        }

        if let url = request.url {
            NetworkDiagnostics.logResponse(url: url, statusCode: httpResponse.statusCode, data: data, method: method, operation: .authentication)
        }

        guard (200 ..< 300).contains(httpResponse.statusCode) else {
            throw Self.authError(statusCode: httpResponse.statusCode, data: data)
        }

        if let expectedStatus, httpResponse.statusCode != expectedStatus {
            throw AppServiceError.message("Сервер вернул неизвестный ответ.")
        }

        if Response.self == EmptyResponse.self, data.isEmpty {
            return EmptyResponse() as! Response
        }

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            if Response.self == EmptyResponse.self {
                return EmptyResponse() as! Response
            }
            throw AppServiceError.message("Сервер авторизации вернул некорректный ответ.")
        }
    }

    private func dataWithRetry(
        for request: URLRequest,
        maxAttempts: Int
    ) async throws -> (Data, URLResponse) {
        var lastError: Error?

        for attempt in 0 ..< max(maxAttempts, 1) {
            do {
                return try await session.data(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if AppErrorPresentation.isCancellation(error) {
                    throw CancellationError()
                }
                lastError = error
                guard attempt + 1 < maxAttempts, Self.shouldRetryConnectionError(error) else {
                    throw error
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }

        throw lastError ?? AppServiceError.message("Не удалось подключиться к серверу авторизации.")
    }

    private static func authError(statusCode: Int, data: Data) -> Error {
        if let payload = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
            switch payload.error {
            case "CODE_RECENTLY_SENT":
                return AppServiceError.message(payload.message ?? "Код уже отправлен. Повторите через минуту.")
            case "INVALID_CODE":
                return AppServiceError.message("Код не подошел или истек.")
            case "USER_BLOCKED":
                return LumaWorkAuthError.accessRevoked
            case "INVALID_CONFIRMATION_EMAIL", "CONFIRMATION_MISMATCH", "PROTECTED_ADMIN", "ACCOUNT_DELETE_CONFLICT":
                if let message = payload.message { return AppServiceError.message(message) }
                return AppServiceError.message("Не удалось удалить аккаунт.")
            default:
                break
            }
        }
        return AppServiceError.http(status: statusCode, fallback: "Ошибка авторизации")
    }

    private static func connectionErrorMessage(from error: Error) -> String {
        guard let urlError = error as? URLError else {
            return "Не удалось подключиться к серверу авторизации."
        }

        switch urlError.code {
        case .notConnectedToInternet:
            return "Нет подключения к интернету для сервера авторизации."
        case .timedOut:
            return "Сервер авторизации не ответил вовремя."
        case .cannotFindHost, .dnsLookupFailed:
            return "Не удалось найти сервер авторизации."
        case .cannotConnectToHost, .networkConnectionLost:
            return "Не удалось подключиться к серверу авторизации."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return "Не удалось установить защищённое соединение с сервером авторизации."
        default:
            return "Не удалось подключиться к серверу авторизации."
        }
    }

    private static func shouldRetryConnectionError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }
}

private enum LumaWorkAuthError: LocalizedError {
    case accessRevoked

    var errorDescription: String? {
        switch self {
        case .accessRevoked:
            return "Доступ был отозван. Для восстановления обратитесь в поддержку."
        }
    }

    static func isAccessRevoked(_ error: Error) -> Bool {
        guard case .accessRevoked = error as? LumaWorkAuthError else { return false }
        return true
    }
}

@MainActor
@Observable
final class AppSessionStore {
    private let api: LumaWorkAuthAPI
    private let emailStorageKey = "LumaWork.auth.email"

    @ObservationIgnored private var activeNewsCache: NewsReaderCache?

    var session: AppSession? {
        didSet {
            guard let previous = oldValue?.user.id, previous != session?.user.id else { return }
            if let activeNewsCache {
                activeNewsCache.close()
            } else {
                NewsReaderCache.clear(accountID: previous)
            }
            activeNewsCache = nil
        }
    }

    func newsCache() -> NewsReaderCache? {
        guard let accountID = session?.user.id else { return nil }
        if let activeNewsCache { return activeNewsCache }
        let cache = NewsReaderCache(accountID: accountID)
        activeNewsCache = cache
        return cache
    }

    var email = ""
    var code = ""
    var isCodeSent = false
    var isLoading = false
    var errorMessage: String?
    var notice: String?
    var isAccessRevoked = false
    var isAvatarUploading = false
    var isOfflineMode = false
    private(set) var didDeleteAccount = false

    init() {
        self.api = LumaWorkAuthAPI(config: AppConfig())
        self.session = LumaWorkSessionKeychain.readSession()
        self.email = session?.user.email ?? UserDefaults.standard.string(forKey: emailStorageKey) ?? ""
    }

    init(api: LumaWorkAuthAPI) {
        self.api = api
        self.session = LumaWorkSessionKeychain.readSession()
        self.email = session?.user.email ?? UserDefaults.standard.string(forKey: emailStorageKey) ?? ""
    }

    var isAuthenticated: Bool {
        session != nil
    }

    var currentEmail: String {
        session?.user.email ?? email
    }

    var authToken: String? {
        session?.token
    }

    var avatarUrl: String? {
        session?.user.avatarUrl
    }

    var userProfile: UserProfileData {
        session?.user.profile ?? .empty
    }

    func restoreSession(showsNetworkBanner: Bool = false) async {
        guard let session else { return }
        isOfflineMode = false
        do {
            let user = try await api.currentUser(token: session.token)
            guard self.session?.token == session.token else { return }
            self.session = AppSession(token: session.token, user: user)
            try? LumaWorkSessionKeychain.saveSession(self.session!)
            email = user.email
            UserDefaults.standard.set(user.email, forKey: emailStorageKey)
        } catch is CancellationError {
            return
        } catch {
            guard self.session?.token == session.token else { return }
            switch AppErrorPresentation.classification(for: error) {
            case .cancellation:
                return
            case .network:
                _ = appUserFacingErrorMessage(
                    error,
                    showsNetworkBanner: showsNetworkBanner
                )
                isOfflineMode = true
                return
            case .domain:
                break
            }
            if LumaWorkAuthError.isAccessRevoked(error) {
                markAccessRevoked()
            } else if case let AppServiceError.http(status, _) = error,
                      status == 401 || status == 403 {
                clearLocalSession()
            } else {
                isOfflineMode = true
            }
        }
    }

    func requestCode() async {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty else {
            errorMessage = "Введите почту."
            return
        }

        isLoading = true
        errorMessage = nil
        notice = nil
        isAccessRevoked = false
        do {
            try await api.requestCode(email: normalizedEmail)
            email = normalizedEmail
            code = ""
            isCodeSent = true
            notice = "Код отправлен на \(normalizedEmail)."
            UserDefaults.standard.set(normalizedEmail, forKey: emailStorageKey)
        } catch {
            handleAuthError(error)
        }
        isLoading = false
    }

    func verifyCode() async {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedCode.count == 6 else {
            errorMessage = "Введите 6-значный код."
            return
        }

        isLoading = true
        errorMessage = nil
        isAccessRevoked = false
        do {
            let session = try await api.verifyCode(email: normalizedEmail, code: normalizedCode)
            try LumaWorkSessionKeychain.saveSession(session)
            didDeleteAccount = false
            self.session = session
            email = session.user.email
            code = ""
            isCodeSent = false
            UserDefaults.standard.set(session.user.email, forKey: emailStorageKey)
        } catch {
            handleAuthError(error)
        }
        isLoading = false
    }

    func logout() async {
        let token = session?.token
        isLoading = true
        clearLocalSession()
        if let token {
            try? await api.logout(token: token)
        }
        isLoading = false
    }

    func deleteAccount(confirmationEmail: String) async throws {
        guard let session else { throw AppServiceError.message("Войдите в аккаунт заново.") }
        let email = confirmationEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email == session.user.email.lowercased() else {
            throw AppServiceError.message("Почта подтверждения не совпадает с почтой аккаунта.")
        }

        try await api.deleteAccount(token: session.token, confirmationEmail: email)
        guard self.session == nil || self.session?.user.id == session.user.id else { return }
        UserDefaults.standard.removeObject(forKey: emailStorageKey)
        self.email = ""
        errorMessage = nil
        didDeleteAccount = true
        clearLocalSession()
    }

    func uploadAvatar(imageData: Data, mimeType: String = "image/jpeg") async {
        guard let session else {
            errorMessage = "Требуется авторизация."
            return
        }
        isAvatarUploading = true
        defer { isAvatarUploading = false }
        errorMessage = nil
        do {
            let user = try await api.uploadAvatar(token: session.token, imageData: imageData, mimeType: mimeType)
            guard self.session?.token == session.token else { return }
            self.session = AppSession(token: session.token, user: user)
            try? LumaWorkSessionKeychain.saveSession(self.session!)
        } catch {
            guard self.session?.token == session.token else { return }
            errorMessage = appUserFacingErrorMessage(error)
        }
    }

    func deleteAvatar() async {
        guard let session else {
            errorMessage = "Требуется авторизация."
            return
        }
        isAvatarUploading = true
        defer { isAvatarUploading = false }
        errorMessage = nil
        do {
            let user = try await api.deleteAvatar(token: session.token)
            guard self.session?.token == session.token else { return }
            self.session = AppSession(token: session.token, user: user)
            try? LumaWorkSessionKeychain.saveSession(self.session!)
        } catch {
            guard self.session?.token == session.token else { return }
            errorMessage = appUserFacingErrorMessage(error)
        }
    }

    func saveProfile(_ profile: UserProfileData, routeSettingsChanges: [String: String] = [:]) async {
        guard let session else {
            errorMessage = "Требуется авторизация."
            return
        }
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            let user = try await api.saveProfile(token: session.token, profile: profile, routeSettingsChanges: routeSettingsChanges)
            guard self.session?.token == session.token else { return }
            self.session = AppSession(token: session.token, user: user)
            try? LumaWorkSessionKeychain.saveSession(self.session!)
        } catch {
            guard self.session?.token == session.token else { return }
            errorMessage = appUserFacingErrorMessage(error)
        }
    }

    func syncRouteAddresses() async {
        guard let original = session, !isOfflineMode else { return }
        let access = try? SimpleOneProtectedAccess.capture(ownerID: original.user.id, authToken: original.token)
        do {
            let user = try await api.syncRouteAddresses(token: original.token, simpleOneAuth: access?.authKey)
            if let access { try SimpleOneProtectedAccess.validate(access) }
            guard session?.token == original.token, session?.user.id == user.id,
                  session?.user.profile == original.user.profile else { return }
            session = AppSession(token: original.token, user: user)
            try? LumaWorkSessionKeychain.saveSession(session!)
        } catch { /* Retain saved addresses; retry when the city or SimpleOne session changes. */ }
    }

    /// Merge against the latest server profile; never replace known account data from a workbook.
    func fillProfileFromGsm(_ profile: GsmProfile, expectedAccountID: String?) async throws {
        guard let expectedAccountID, let originalSession = session, originalSession.user.id == expectedAccountID else {
            throw AppServiceError.message("Аккаунт изменился. Откройте ГСМ профиль заново.")
        }
        let current = try await api.currentUser(token: originalSession.token)
        guard session?.token == originalSession.token, current.id == expectedAccountID,
              session?.user.id == expectedAccountID else {
            throw AppServiceError.message("Аккаунт изменился. Откройте ГСМ профиль заново.")
        }
        let existing = current.profile ?? .empty
        let filled = profile.fillingUserProfile(existing)
        let user: AppUser
        if filled == existing { user = current }
        else { user = try await api.saveProfile(token: originalSession.token, profile: filled) }
        guard session?.token == originalSession.token, session?.user.id == expectedAccountID, user.id == expectedAccountID else {
            throw AppServiceError.message("Аккаунт изменился. Откройте ГСМ профиль заново.")
        }
        session = AppSession(token: originalSession.token, user: user)
        try? LumaWorkSessionKeychain.saveSession(session!)
    }

    private func clearLocalSession() {
        LumaWorkSessionKeychain.deleteSession()
        session = nil
        code = ""
        isCodeSent = false
        isAccessRevoked = false
        isOfflineMode = false
        notice = nil
    }

    func resetAccessRevoked() {
        code = ""
        isCodeSent = false
        isAccessRevoked = false
        errorMessage = nil
        notice = nil
    }

    private func handleAuthError(_ error: Error) {
        if LumaWorkAuthError.isAccessRevoked(error) {
            markAccessRevoked()
            return
        }
        errorMessage = appUserFacingErrorMessage(error)
    }

    private func markAccessRevoked() {
        LumaWorkSessionKeychain.deleteSession()
        session = nil
        code = ""
        isCodeSent = false
        isAccessRevoked = true
        isOfflineMode = false
        errorMessage = nil
        notice = nil
    }
}

private extension String {
    nonisolated var nilIfBlank: String? {
        isEmpty ? nil : self
    }
}

struct LumaWorkSessionKeychain {
    private static let service = "LumaWork.AppSession"
    private static let account = "auth"

    static func readSession() -> AppSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(AppSession.self, from: data)
    }

    static func saveSession(_ session: AppSession) throws {
        if readSession()?.user.id != session.user.id { SimpleOneSessionKeychain.deleteAuthKey() }
        let data = try JSONEncoder().encode(session)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            return
        }
        if status != errSecItemNotFound {
            throw AppServiceError.message("Не удалось обновить сессию.")
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw AppServiceError.message("Не удалось сохранить сессию.")
        }
    }

    static func deleteSession() {
        SimpleOneSessionKeychain.deleteAuthKey()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

struct AppAuthScreen: View {
    @Bindable var store: AppSessionStore
    @FocusState private var focusedField: Field?
    @State private var lastSubmittedCode = ""

    private enum Field {
        case email
    }

    var body: some View {
        ZStack {
            AppTheme.background
                .ignoresSafeArea()

            VStack(spacing: 22) {
                Spacer(minLength: 20)

                VStack(spacing: 10) {
                    Image(systemName: "person.badge.key.fill")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryTint)

                    Text(authTitle)
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(AppTheme.ink)

                    Text(authSubtitle)
                        .font(.body)
                        .foregroundStyle(AppTheme.mutedTint)
                        .multilineTextAlignment(.center)
                }
                .padding(.bottom, 8)

                VStack(spacing: 14) {
                    if store.isAccessRevoked {
                        AuthAccessRevokedNotice {
                            AppHaptics.trigger()
                            store.resetAccessRevoked()
                            focusedField = .email
                        }
                    } else if !store.isCodeSent {
                        TextField("Почта", text: $store.email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .email)
                            .padding(.horizontal, 16)
                            .frame(height: 54)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                        Button {
                            AppHaptics.trigger()
                            Task { await store.requestCode() }
                        } label: {
                            HStack(spacing: 8) {
                                if store.isLoading {
                                    ProgressView()
                                }
                                Text("Получить код")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(minWidth: 178)
                            .frame(height: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isLoading)
                    } else {
                        AppOneTimeCodeInput(code: $store.code, isLoading: store.isLoading)
                            .padding(.top, 2)

                        Button("Отправить код повторно") {
                            AppHaptics.trigger()
                            lastSubmittedCode = ""
                            Task { await store.requestCode() }
                        }
                        .font(.subheadline.weight(.medium))
                        .disabled(store.isLoading)
                    }
                }

                if let notice = store.notice {
                    AppNoticeBanner(
                        text: notice,
                        tint: AppTheme.primaryTint,
                        style: .success
                    )
                }

                if let errorMessage = store.errorMessage {
                    AppNoticeBanner(
                        text: errorMessage,
                        tint: AppTheme.dangerTint,
                        isCritical: true,
                        style: .error
                    )
                }

                Spacer(minLength: 20)
            }
            .padding(.horizontal, 24)
        }
        .task {
            focusedField = store.isCodeSent || store.isAccessRevoked ? nil : .email
        }
        .onChange(of: store.code) { _, newValue in
            guard !store.isAccessRevoked else { return }
            let normalizedCode = String(newValue.filter(\.isNumber).prefix(6))
            if normalizedCode != newValue {
                store.code = normalizedCode
                return
            }

            guard store.isCodeSent,
                  normalizedCode.count == 6,
                  normalizedCode != lastSubmittedCode,
                  !store.isLoading else { return }

            lastSubmittedCode = normalizedCode
            AppHaptics.trigger()
            Task { await store.verifyCode() }
        }
        .onChange(of: store.isCodeSent) { _, isCodeSent in
            if !isCodeSent {
                focusedField = store.isAccessRevoked ? nil : .email
                lastSubmittedCode = ""
            }
        }
        .onChange(of: store.isAccessRevoked) { _, isAccessRevoked in
            focusedField = isAccessRevoked || store.isCodeSent ? nil : .email
            lastSubmittedCode = ""
        }
    }

    private var authTitle: String {
        if store.isAccessRevoked {
            return "Доступ отозван"
        }
        return store.isCodeSent ? "Введите код" : "Вход"
    }

    private var authSubtitle: String {
        if store.isAccessRevoked {
            return "Авторизация для этого аккаунта недоступна."
        }
        return store.isCodeSent
            ? "Введите 6 цифр из письма."
            : "Введите почту: если аккаунта нет, он будет создан после подтверждения кода."
    }
}

private struct AuthAccessRevokedNotice: View {
    let onReset: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.slash.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(AppTheme.dangerTint)

            Text("Доступ был отозван.")
                .font(.headline.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .multilineTextAlignment(.center)

            VStack(spacing: 4) {
                Text("Для восстановления обратитесь в поддержку:")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.mutedTint)
                    .multilineTextAlignment(.center)

                if let supportEmail, let supportEmailURL {
                    Link(supportEmail, destination: supportEmailURL)
                        .font(.subheadline.weight(.semibold))
                }
            }

            Button("Ввести другую почту", action: onReset)
                .font(.subheadline.weight(.medium))
                .buttonStyle(.bordered)
                .padding(.top, 4)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var supportEmail: String? {
        AppConfig().supportEmail
    }

    private var supportEmailURL: URL? {
        guard let supportEmail else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = supportEmail
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Отозван доступ к приложению Инженер")
        ]
        return components.url
    }
}

struct AppOneTimeCodeInput: View {
    @Binding var code: String
    var isLoading: Bool
    @FocusState private var isFocused: Bool

    private let length = 6

    var body: some View {
        ZStack {
            TextField("", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($isFocused)
                .disabled(isLoading)
                .frame(width: 1, height: 1)
                .opacity(0.01)

            HStack(spacing: 9) {
                ForEach(0..<length, id: \.self) { index in
                    Text(character(at: index))
                        .font(.title2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                        .frame(width: 46, height: 54)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(isFocused && index == activeIndex ? AppTheme.primaryTint.opacity(0.8) : .white.opacity(0.08), lineWidth: 1)
                        }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                isFocused = true
            }
        }
        .frame(height: 58)
        .onAppear {
            isFocused = true
        }
        .onChange(of: code) { _, newValue in
            let normalizedCode = String(newValue.filter(\.isNumber).prefix(length))
            if normalizedCode != newValue {
                code = normalizedCode
            }
        }
    }

    private var activeIndex: Int {
        min(code.count, length - 1)
    }

    private func character(at index: Int) -> String {
        guard index < code.count else { return "" }
        let characterIndex = code.index(code.startIndex, offsetBy: index)
        return String(code[characterIndex])
    }
}

private struct CurrentUserResponse: Decodable {
    var user: AppUser
}

private struct ErrorResponse: Decodable {
    var error: String?
    var message: String?
}

private struct EmptyResponse: Decodable {}
