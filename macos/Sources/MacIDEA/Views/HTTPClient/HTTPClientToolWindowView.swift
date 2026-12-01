import AppKit
import SwiftUI
import MacIDEACoreContracts

private enum HTTPClientSidebarTab: String, CaseIterable, Identifiable {
    case collections = "Collections"
    case history = "History"

    var id: String { rawValue }
}

private enum HTTPClientRequestTab: String, CaseIterable, Identifiable {
    case params = "Params"
    case headers = "Headers"
    case auth = "Auth"
    case body = "Body"
    case tests = "Tests & Extract"
    case settings = "Settings"

    var id: String { rawValue }
}

private enum HTTPClientResponseTab: String, CaseIterable, Identifiable {
    case body = "Body"
    case headers = "Headers"
    case cookies = "Cookies"
    case assertions = "Assertions"
    case extracted = "Extracted"

    var id: String { rawValue }
}

private enum HTTPClientImportMode: String, CaseIterable, Identifiable {
    case curl = "cURL"
    case postman = "Postman v2.1 JSON"
    case httpFile = ".http File"

    var id: String { rawValue }
}

private let httpMethodOptions = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

struct HTTPClientToolWindowView: View {
    @EnvironmentObject private var model: AppModel
    @State private var sidebarTab: HTTPClientSidebarTab = .collections
    @State private var isSidebarShown = true
    @State private var searchQuery = ""
    @State private var selectedCollectionID: UUID?
    @State private var selectedRequestID: UUID?
    @State private var draftRequest = HTTPRequestItem()
    @State private var requestTab: HTTPClientRequestTab = .params
    @State private var responseTab: HTTPClientResponseTab = .body
    @State private var showPrettyBody = true
    @State private var lastResponse: HTTPResponseSnapshot?
    @State private var lastErrorMessage: String?
    @State private var isSending = false
    @State private var activeOperationID: String?
    @State private var activeTask: Task<Void, Never>?
    @State private var isEnvironmentsSheetPresented = false
    @State private var isImportSheetPresented = false
    @State private var importMode: HTTPClientImportMode = .curl
    @State private var importText = ""
    @State private var importError: String?
    @State private var hasLoadedInitialSelection = false

    private var workspaceState: HTTPClientWorkspaceState {
        model.httpClientWorkspaceState
    }

    private var activeEnvironment: HTTPEnvironmentItem? {
        guard let activeID = workspaceState.activeEnvironmentID else { return nil }
        return workspaceState.environments.first { $0.id == activeID }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            if let error = model.httpClientActivationError {
                activationErrorView(error)
            } else if model.httpClientCapability == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MacIDEASplitPaneView(
                    axis: .horizontal,
                    placement: .leading,
                    defaultSize: 220,
                    minimum: 170,
                    maximum: 360,
                    showsIdleDivider: true,
                    isSizedPaneVisible: isSidebarShown,
                    sized: { sidebarPane },
                    flexible: { requestResponseSplit }
                )
            }
        }
        .macideaWorkbenchSurface(MacIDEATheme.window)
        .task {
            _ = await model.activateHTTPClientModule()
            syncInitialSelectionIfNeeded()
            consumeIncomingImportIfNeeded()
        }
        .onChange(of: model.httpClientWorkspaceState.collections.map(\.id)) { _ in
            syncInitialSelectionIfNeeded()
        }
        .onChange(of: model.httpClientIncomingImport?.id) { _ in
            consumeIncomingImportIfNeeded()
        }
        .onDisappear {
            cancelActiveRequest()
        }
        .sheet(isPresented: $isEnvironmentsSheetPresented) {
            HTTPClientEnvironmentsSheet(
                environments: workspaceState.environments,
                activeEnvironmentID: workspaceState.activeEnvironmentID,
                onSave: { environments, activeID in
                    var updated = workspaceState
                    updated.environments = environments
                    updated.activeEnvironmentID = activeID
                    model.saveHTTPClientWorkspaceState(updated)
                }
            )
        }
        .sheet(isPresented: $isImportSheetPresented) {
            HTTPClientImportSheet(
                mode: $importMode,
                text: $importText,
                errorMessage: $importError,
                onImport: { performImport() }
            )
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                isSidebarShown.toggle()
            } label: {
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 12, weight: .medium))
            }
            .macideaIconButton()
            .help("Collections")

            Image(systemName: "network")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MacIDEATheme.accent)
            Text(LocalizedStringKey("HTTP Client"))
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)

            Spacer(minLength: 4)

            Picker("", selection: Binding(
                get: { workspaceState.activeEnvironmentID },
                set: { newID in
                    var updated = workspaceState
                    updated.activeEnvironmentID = newID
                    model.saveHTTPClientWorkspaceState(updated)
                }
            )) {
                Text(LocalizedStringKey("No Environment")).tag(UUID?.none)
                ForEach(workspaceState.environments) { env in
                    Text(env.name).tag(Optional(env.id))
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 145)

            Button {
                isEnvironmentsSheetPresented = true
            } label: {
                Image(systemName: "key.horizontal")
                    .font(.system(size: 11.5))
            }
            .macideaIconButton()
            .help(String(localized: "Manage Environments…"))

            Menu {
                Button(LocalizedStringKey("Import…")) {
                    importError = nil
                    isImportSheetPresented = true
                }
                Button(LocalizedStringKey("Copy as cURL")) {
                    copyActiveRequestAsCURL()
                }
                Button(LocalizedStringKey("Export Postman JSON")) {
                    exportSelectedCollectionToPostman()
                }
                .disabled(selectedCollection == nil)
                Divider()
                Button(LocalizedStringKey("Manage Environments…")) {
                    isEnvironmentsSheetPresented = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button {
                model.closeDockedTool(.httpClient, defaultZone: .rightTop)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .semibold))
            }
            .macideaIconButton()
            .help(String(localized: "Hide"))
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
    }

    // MARK: - Sidebar (Collections & History)

    private var sidebarPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("", selection: $sidebarTab) {
                    ForEach(HTTPClientSidebarTab.allCases) { tab in
                        Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
            }
            .padding(8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                TextField("Filter…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if sidebarTab == .collections {
                    Button {
                        addCollection()
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11.5))
                    }
                    .macideaIconButton()
                    .help(String(localized: "New Collection"))
                } else if !workspaceState.history.isEmpty {
                    Button {
                        var updated = workspaceState
                        updated.history = []
                        model.saveHTTPClientWorkspaceState(updated)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                    }
                    .macideaIconButton()
                    .help(String(localized: "Clear History"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    switch sidebarTab {
                    case .collections:
                        collectionsList
                    case .history:
                        historyList
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .macideaWorkbenchSurface(MacIDEATheme.sidebar)
    }

    private var collectionsList: some View {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ForEach(workspaceState.collections) { collection in
            let requests = query.isEmpty
                ? collection.requests
                : collection.requests.filter {
                    $0.name.lowercased().contains(query)
                        || $0.url.lowercased().contains(query)
                        || $0.method.lowercased().contains(query)
                }
            if query.isEmpty || !requests.isEmpty || collection.name.lowercased().contains(query) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Text(collection.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            addRequest(to: collection.id)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .macideaIconButton()
                        .help(String(localized: "New Request"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .macideaContextMenu {
                        var items: [MacIDEAContextMenuItem] = [
                            .action("New Request", systemImage: "plus") { addRequest(to: collection.id) },
                            .action("Export Postman JSON", systemImage: "square.and.arrow.up") {
                                exportCollectionToPostman(collection)
                            }
                        ]
                        if workspaceState.collections.count > 1 {
                            items.append(.separator)
                            items.append(.action("Delete Collection", systemImage: "trash", role: .destructive) {
                                deleteCollection(collection.id)
                            })
                        }
                        return items
                    }

                    ForEach(requests) { req in
                        let isSelected = req.id == selectedRequestID
                        HStack(spacing: 6) {
                            httpMethodBadge(req.method)
                            Text(req.name.isEmpty ? req.url : req.name)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                                .foregroundStyle(MacIDEATheme.primaryText)
                            Spacer()
                        }
                        .padding(.leading, 20)
                        .padding(.trailing, 8)
                        .padding(.vertical, 4)
                        .background(isSelected ? MacIDEATheme.selection : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectRequest(req, in: collection.id)
                        }
                        .macideaContextMenu {
                            [
                                .action("Duplicate", systemImage: "plus.square.on.square") {
                                    duplicateRequest(req, in: collection.id)
                                },
                                .action("Copy as cURL", systemImage: "terminal") {
                                    copyRequestAsCURL(req)
                                },
                                .separator,
                                .action("Delete", systemImage: "trash", role: .destructive) {
                                    deleteRequest(req.id, from: collection.id)
                                }
                            ]
                        }
                    }
                }
            }
        }
    }

    private var historyList: some View {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let items = query.isEmpty
            ? workspaceState.history
            : workspaceState.history.filter {
                $0.request.url.lowercased().contains(query)
                    || $0.request.method.lowercased().contains(query)
            }
        return Group {
            if items.isEmpty {
                Text("No request history yet")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .padding(12)
            } else {
                ForEach(items) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            httpMethodBadge(entry.request.method)
                            Text(entry.request.url)
                                .font(.system(size: 11, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            if let status = entry.status {
                                Text("\(status)")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(statusColor(status))
                            } else if entry.errorMessage != nil {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(MacIDEATheme.warning)
                            }
                        }
                        HStack(spacing: 6) {
                            Text(entry.timestamp, style: .time)
                            if let totalMs = entry.totalMs {
                                Text("· \(totalMs) ms")
                            }
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        draftRequest = entry.request
                        selectedRequestID = nil
                    }
                }
            }
        }
    }

    // MARK: - Request & Response Split

    private var requestResponseSplit: some View {
        MacIDEASplitPaneView(
            axis: .vertical,
            placement: .leading,
            defaultSize: 280,
            minimum: 180,
            maximum: 560,
            showsIdleDivider: true,
            isSizedPaneVisible: true,
            sized: { requestBuilderPane },
            flexible: { responseInspectorPane }
        )
    }

    private var requestBuilderPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("", selection: $draftRequest.method) {
                    ForEach(httpMethodOptions, id: \.self) { method in
                        Text(method).tag(method)
                    }
                }
                .labelsHidden()
                .frame(width: 88)
                .controlSize(.small)

                TextField("https://api.example.com/v1/items or {{baseUrl}}/path", text: $draftRequest.url)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit { sendActiveRequest() }

                if isSending {
                    Button(role: .destructive) {
                        cancelActiveRequest()
                    } label: {
                        Label("Cancel", systemImage: "stop.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button {
                        sendActiveRequest()
                    } label: {
                        Label(LocalizedStringKey("Send"), systemImage: "paperplane.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MacIDEATheme.accent)
                    .controlSize(.small)
                    .disabled(draftRequest.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Button {
                    saveDraftToCollection()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 12))
                }
                .macideaIconButton()
                .help("Save")
            }
            .padding(8)

            HStack(spacing: 6) {
                TextField("Request Name", text: $draftRequest.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Spacer()
                ForEach(HTTPClientRequestTab.allCases) { tab in
                    Button {
                        requestTab = tab
                    } label: {
                        HStack(spacing: 4) {
                            Text(LocalizedStringKey(tab.rawValue))
                                .font(.system(size: 11, weight: requestTab == tab ? .semibold : .regular))
                            if let count = badgeCount(for: tab), count > 0 {
                                Text("\(count)")
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 4)
                                    .background(MacIDEATheme.accent.opacity(0.18))
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(requestTab == tab ? MacIDEATheme.selection : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .macideaPointer()
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            requestTabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var requestTabContent: some View {
        switch requestTab {
        case .params:
            HTTPKeyValueTableEditor(
                items: $draftRequest.queryParams,
                keyPlaceholder: "Parameter",
                valuePlaceholder: "Value or {{var}}",
                supportsFileToggle: false
            )
        case .headers:
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button("+ Accept: JSON") {
                        draftRequest.headers.append(HTTPKeyValueItem(key: "Accept", value: "application/json"))
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10.5))
                    Button("+ Content-Type: JSON") {
                        draftRequest.headers.append(HTTPKeyValueItem(key: "Content-Type", value: "application/json"))
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10.5))
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(MacIDEATheme.raised.opacity(0.5))
                HTTPKeyValueTableEditor(
                    items: $draftRequest.headers,
                    keyPlaceholder: "Header",
                    valuePlaceholder: "Value or {{var}}",
                    supportsFileToggle: false
                )
            }
        case .auth:
            authEditor
        case .body:
            bodyEditor
        case .tests:
            testsAndExtractionsEditor
        case .settings:
            settingsEditor
        }
    }

    private var authEditor: some View {
        let modeBinding = Binding<String>(
            get: {
                switch draftRequest.auth {
                case .none: "none"
                case .bearer: "bearer"
                case .basic: "basic"
                case .apiKey: "apiKey"
                }
            },
            set: { newMode in
                switch newMode {
                case "bearer": draftRequest.auth = .bearer(token: "")
                case "basic": draftRequest.auth = .basic(username: "", password: "")
                case "apiKey": draftRequest.auth = .apiKey(key: "X-API-Key", value: "", inQuery: false)
                default: draftRequest.auth = .none
                }
            }
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Auth Type", selection: modeBinding) {
                    Text("No Auth").tag("none")
                    Text("Bearer Token").tag("bearer")
                    Text("Basic Auth").tag("basic")
                    Text("API Key").tag("apiKey")
                }
                .pickerStyle(.segmented)
                .controlSize(.small)

                switch draftRequest.auth {
                case .none:
                    Text("This request does not attach authentication headers.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                case let .bearer(token):
                    TextField("Token (e.g. {{apiToken}})", text: Binding(
                        get: { token },
                        set: { draftRequest.auth = .bearer(token: $0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                case let .basic(username, password):
                    TextField("Username", text: Binding(
                        get: { username },
                        set: { draftRequest.auth = .basic(username: $0, password: password) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    SecureField("Password or {{password}}", text: Binding(
                        get: { password },
                        set: { draftRequest.auth = .basic(username: username, password: $0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                case let .apiKey(key, value, inQuery):
                    HStack(spacing: 8) {
                        TextField("Key", text: Binding(
                            get: { key },
                            set: { draftRequest.auth = .apiKey(key: $0, value: value, inQuery: inQuery) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        TextField("Value", text: Binding(
                            get: { value },
                            set: { draftRequest.auth = .apiKey(key: key, value: $0, inQuery: inQuery) }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                    Toggle("Pass in query string instead of header", isOn: Binding(
                        get: { inQuery },
                        set: { draftRequest.auth = .apiKey(key: key, value: value, inQuery: $0) }
                    ))
                    .font(.system(size: 11.5))
                }
            }
            .padding(10)
        }
    }

    private var bodyEditor: some View {
        let modeBinding = Binding<String>(
            get: {
                switch draftRequest.body {
                case .none: "none"
                case .json: "json"
                case .raw: "raw"
                case .formUrlEncoded: "form"
                case .multipart: "multipart"
                case .graphql: "graphql"
                }
            },
            set: { newMode in
                switch newMode {
                case "json": draftRequest.body = .json(text: "{\n  \n}")
                case "raw": draftRequest.body = .raw(text: "", contentType: "text/plain")
                case "form": draftRequest.body = .formUrlEncoded(fields: [HTTPKeyValueItem()])
                case "multipart": draftRequest.body = .multipart(fields: [HTTPKeyValueItem()])
                case "graphql": draftRequest.body = .graphql(query: "query {\n  \n}", variables: "{}")
                default: draftRequest.body = .none
                }
            }
        )
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("", selection: modeBinding) {
                    Text("None").tag("none")
                    Text("JSON").tag("json")
                    Text("Raw").tag("raw")
                    Text("Form").tag("form")
                    Text("Multipart").tag("multipart")
                    Text("GraphQL").tag("graphql")
                }
                .pickerStyle(.segmented)
                .controlSize(.small)

                if case let .json(text) = draftRequest.body {
                    Button(LocalizedStringKey("Format JSON")) {
                        if let formatted = prettyFormatJSON(text) {
                            draftRequest.body = .json(text: formatted)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(8)

            switch draftRequest.body {
            case .none:
                Text("No request body")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .json(text):
                TextEditor(text: Binding(
                    get: { text },
                    set: { draftRequest.body = .json(text: $0) }
                ))
                .font(.system(size: 12, design: .monospaced))
                .padding(4)
            case let .raw(text, contentType):
                VStack(spacing: 6) {
                    HStack {
                        Text("Content-Type:")
                            .font(.system(size: 11))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        TextField("text/plain", text: Binding(
                            get: { contentType },
                            set: { draftRequest.body = .raw(text: text, contentType: $0) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    }
                    .padding(.horizontal, 8)
                    TextEditor(text: Binding(
                        get: { text },
                        set: { draftRequest.body = .raw(text: $0, contentType: contentType) }
                    ))
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 4)
                }
            case let .formUrlEncoded(fields):
                HTTPKeyValueTableEditor(
                    items: Binding(
                        get: { fields },
                        set: { draftRequest.body = .formUrlEncoded(fields: $0) }
                    ),
                    keyPlaceholder: "Field",
                    valuePlaceholder: "Value",
                    supportsFileToggle: false
                )
            case let .multipart(fields):
                HTTPKeyValueTableEditor(
                    items: Binding(
                        get: { fields },
                        set: { draftRequest.body = .multipart(fields: $0) }
                    ),
                    keyPlaceholder: "Part Name",
                    valuePlaceholder: "Value or File Path",
                    supportsFileToggle: true
                )
            case let .graphql(query, variables):
                VStack(spacing: 6) {
                    TextEditor(text: Binding(
                        get: { query },
                        set: { draftRequest.body = .graphql(query: $0, variables: variables) }
                    ))
                    .font(.system(size: 12, design: .monospaced))
                    Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                    TextField("Variables JSON (e.g. {\"id\": 1})", text: Binding(
                        get: { variables },
                        set: { draftRequest.body = .graphql(query: query, variables: $0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(6)
                }
            }
        }
    }

    private var testsAndExtractionsEditor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(LocalizedStringKey("Assertions"))
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Button(LocalizedStringKey("Add Assertion")) {
                        draftRequest.assertions.append(HTTPAssertionRule(kind: .status2xx, target: "", expected: "200"))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                ForEach($draftRequest.assertions) { ruleBinding in
                    HTTPAssertionRowView(rule: ruleBinding) {
                        let targetID = ruleBinding.wrappedValue.id
                        draftRequest.assertions.removeAll { $0.id == targetID }
                    }
                }

                Divider()

                HStack {
                    Text(LocalizedStringKey("Variable Extraction"))
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Button(LocalizedStringKey("Add Extraction")) {
                        draftRequest.extractions.append(HTTPExtractionRule(variableName: "token", source: .jsonPath, path: "$.data.token"))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                ForEach($draftRequest.extractions) { ruleBinding in
                    HTTPExtractionRowView(rule: ruleBinding) {
                        let targetID = ruleBinding.wrappedValue.id
                        draftRequest.extractions.removeAll { $0.id == targetID }
                    }
                }
            }
            .padding(10)
        }
    }

    private var settingsEditor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Timeout (ms):")
                        .font(.system(size: 11.5))
                    TextField("30000", value: $draftRequest.timeoutMs, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                        .font(.system(size: 11.5, design: .monospaced))
                }
                Toggle("Follow HTTP redirects", isOn: $draftRequest.followRedirects)
                    .font(.system(size: 11.5))
                Toggle("Verify TLS certificates", isOn: $draftRequest.verifyTLS)
                    .font(.system(size: 11.5))
                HStack {
                    Text("Proxy URL:")
                        .font(.system(size: 11.5))
                    TextField("http://127.0.0.1:8888 (optional)", text: Binding(
                        get: { workspaceState.proxyURL },
                        set: { newValue in
                            var updated = workspaceState
                            updated.proxyURL = newValue
                            model.saveHTTPClientWorkspaceState(updated)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                }
            }
            .padding(10)
        }
    }

    // MARK: - Response Inspector

    private var responseInspectorPane: some View {
        VStack(spacing: 0) {
            if let error = lastErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MacIDEATheme.warning)
                    Text(error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(10)
                .background(Color.orange.opacity(0.10))
                Spacer()
            } else if let response = lastResponse {
                responseSummaryBar(response)
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                responseBodyTabs(response)
            } else if isSending {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Sending HTTP request via Rust reqwest engine…")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "paperplane")
                        .font(.system(size: 22))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                    Text("Press Send to execute this request")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .macideaWorkbenchSurface(MacIDEATheme.editor)
    }

    private func responseSummaryBar(_ response: HTTPResponseSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("\(response.status) \(response.statusText)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(statusColor(response.status))
                .clipShape(RoundedRectangle(cornerRadius: 4))

            Text(response.httpVersion)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(MacIDEATheme.secondaryText)

            Text("\(response.timing.totalMs) ms")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(MacIDEATheme.primaryText)
                .help("TTFB: \(response.timing.ttfbMs) ms · Download: \(response.timing.downloadMs) ms")

            Text(ByteCountFormatter.string(fromByteCount: Int64(response.sizeBytes), countStyle: .file))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(MacIDEATheme.secondaryText)

            if !response.assertionResults.isEmpty {
                let passed = response.assertionResults.filter(\.passed).count
                let total = response.assertionResults.count
                Text("Tests \(passed)/\(total)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(passed == total ? MacIDEATheme.success : MacIDEATheme.warning)
            }

            Spacer()

            if responseTab == .body && response.prettyBody != nil {
                Picker("", selection: $showPrettyBody) {
                    Text(LocalizedStringKey("Pretty")).tag(true)
                    Text(LocalizedStringKey("Raw")).tag(false)
                }
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: 110)
            }

            Button {
                model.platformUI.copyToClipboard(showPrettyBody ? (response.prettyBody ?? response.body) : response.body)
                model.showNotification("Copied response body")
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 11))
            }
            .macideaIconButton()
            .help("Copy")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(MacIDEATheme.toolHeader)
    }

    private func responseBodyTabs(_ response: HTTPResponseSnapshot) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(HTTPClientResponseTab.allCases) { tab in
                    Button {
                        responseTab = tab
                    } label: {
                        HStack(spacing: 4) {
                            Text(LocalizedStringKey(tab.rawValue))
                                .font(.system(size: 11, weight: responseTab == tab ? .semibold : .regular))
                            if let count = responseBadgeCount(for: tab, response: response), count > 0 {
                                Text("\(count)")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(responseTab == tab ? MacIDEATheme.selection : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .macideaPointer()
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            switch responseTab {
            case .body:
                let fullBody = showPrettyBody ? (response.prettyBody ?? response.body) : response.body
                let maxPreviewCharacters = 262_144
                let isPreviewCapped = fullBody.count > maxPreviewCharacters
                let renderedBody = isPreviewCapped
                    ? String(fullBody.prefix(maxPreviewCharacters))
                    : fullBody
                VStack(spacing: 0) {
                    if response.truncated || response.isBinary || isPreviewCapped {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                            Text(response.isBinary
                                 ? "Binary response encoded as Base64."
                                 : (isPreviewCapped
                                    ? "Showing first 256 KB for responsive rendering. Use Copy to copy the full response."
                                    : "Large response body truncated to keep UI responsive."))
                                .font(.system(size: 11))
                            Spacer()
                        }
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(MacIDEATheme.raised)
                    }
                    ScrollView([.vertical, .horizontal]) {
                        Text(renderedBody)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                }
            case .headers:
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(response.headers) { header in
                            HStack(alignment: .top, spacing: 8) {
                                Text(header.key)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .frame(width: 170, alignment: .leading)
                                Text(header.value)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                                    .textSelection(.enabled)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(.vertical, 6)
                }
            case .cookies:
                ScrollView {
                    if response.cookies.isEmpty {
                        Text("No cookies returned")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .padding(12)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(response.cookies) { cookie in
                                HStack(spacing: 8) {
                                    Text(cookie.name)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    Text(cookie.value)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                        .textSelection(.enabled)
                                    Spacer()
                                    if let path = cookie.path {
                                        Text(path)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(MacIDEATheme.tertiaryText)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            case .assertions:
                ScrollView {
                    if response.assertionResults.isEmpty {
                        Text("No assertions configured for this request")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .padding(12)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(response.assertionResults) { result in
                                HStack(spacing: 8) {
                                    Image(systemName: result.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(result.passed ? MacIDEATheme.success : Color.red)
                                    Text(result.message)
                                        .font(.system(size: 11.5))
                                    Spacer()
                                    if !result.actual.isEmpty {
                                        Text(result.actual)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(MacIDEATheme.secondaryText)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 10)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            case .extracted:
                ScrollView {
                    if response.extractedVariables.isEmpty {
                        Text("No variables extracted from this response")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .padding(12)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(response.extractedVariables.keys.sorted(), id: \.self) { key in
                                HStack(spacing: 8) {
                                    Text("{{\(key)}}")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.accent)
                                    Text(response.extractedVariables[key] ?? "")
                                        .font(.system(size: 11, design: .monospaced))
                                        .textSelection(.enabled)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
        }
    }

    // MARK: - Actions & Execution

    private var selectedCollection: HTTPCollectionItem? {
        if let selectedCollectionID,
           let match = workspaceState.collections.first(where: { $0.id == selectedCollectionID }) {
            return match
        }
        return workspaceState.collections.first
    }

    private func syncInitialSelectionIfNeeded() {
        guard !hasLoadedInitialSelection else { return }
        if let firstCollection = workspaceState.collections.first {
            selectedCollectionID = firstCollection.id
            if let firstRequest = firstCollection.requests.first {
                selectedRequestID = firstRequest.id
                draftRequest = firstRequest
            }
            hasLoadedInitialSelection = true
        }
    }

    private func consumeIncomingImportIfNeeded() {
        guard let incoming = model.httpClientIncomingImport else { return }
        model.httpClientIncomingImport = nil
        var updated = workspaceState
        let collection = HTTPCollectionItem(name: incoming.collectionName, requests: incoming.requests)
        updated.collections.insert(collection, at: 0)
        mergeExtractedVariables(incoming.variables, into: &updated)
        model.saveHTTPClientWorkspaceState(updated)
        selectedCollectionID = collection.id
        if let first = collection.requests.first {
            selectedRequestID = first.id
            draftRequest = first
        }
        model.showNotification("Imported \(incoming.requests.count) HTTP request(s) from \(incoming.collectionName)")
    }

    private func selectRequest(_ request: HTTPRequestItem, in collectionID: UUID) {
        selectedCollectionID = collectionID
        selectedRequestID = request.id
        draftRequest = request
        lastErrorMessage = nil
    }

    private func addCollection() {
        var updated = workspaceState
        let nextIndex = updated.collections.count + 1
        let request = HTTPRequestItem(name: "New Request", method: "GET", url: "{{baseUrl}}/get")
        let collection = HTTPCollectionItem(name: "Collection \(nextIndex)", requests: [request])
        updated.collections.append(collection)
        model.saveHTTPClientWorkspaceState(updated)
        selectedCollectionID = collection.id
        selectedRequestID = request.id
        draftRequest = request
    }

    private func deleteCollection(_ collectionID: UUID) {
        var updated = workspaceState
        updated.collections.removeAll { $0.id == collectionID }
        model.saveHTTPClientWorkspaceState(updated)
        if selectedCollectionID == collectionID {
            selectedCollectionID = updated.collections.first?.id
            if let firstReq = updated.collections.first?.requests.first {
                selectedRequestID = firstReq.id
                draftRequest = firstReq
            } else {
                selectedRequestID = nil
                draftRequest = HTTPRequestItem()
            }
        }
    }

    private func addRequest(to collectionID: UUID) {
        var updated = workspaceState
        guard let index = updated.collections.firstIndex(where: { $0.id == collectionID }) else { return }
        let request = HTTPRequestItem(name: "New Request", method: "GET", url: "{{baseUrl}}/")
        updated.collections[index].requests.append(request)
        model.saveHTTPClientWorkspaceState(updated)
        selectedCollectionID = collectionID
        selectedRequestID = request.id
        draftRequest = request
    }

    private func duplicateRequest(_ request: HTTPRequestItem, in collectionID: UUID) {
        var updated = workspaceState
        guard let index = updated.collections.firstIndex(where: { $0.id == collectionID }) else { return }
        var copy = request
        copy.id = UUID()
        copy.name = "\(request.name) Copy"
        updated.collections[index].requests.append(copy)
        model.saveHTTPClientWorkspaceState(updated)
        selectedCollectionID = collectionID
        selectedRequestID = copy.id
        draftRequest = copy
    }

    private func deleteRequest(_ requestID: UUID, from collectionID: UUID) {
        var updated = workspaceState
        guard let index = updated.collections.firstIndex(where: { $0.id == collectionID }) else { return }
        updated.collections[index].requests.removeAll { $0.id == requestID }
        model.saveHTTPClientWorkspaceState(updated)
        if selectedRequestID == requestID {
            selectedRequestID = updated.collections[index].requests.first?.id
            if let next = updated.collections[index].requests.first {
                draftRequest = next
            }
        }
    }

    private func saveDraftToCollection() {
        var updated = workspaceState
        if let colID = selectedCollectionID,
           let colIndex = updated.collections.firstIndex(where: { $0.id == colID }) {
            if let reqID = selectedRequestID,
               let reqIndex = updated.collections[colIndex].requests.firstIndex(where: { $0.id == reqID }) {
                updated.collections[colIndex].requests[reqIndex] = draftRequest
            } else {
                var saved = draftRequest
                saved.id = UUID()
                updated.collections[colIndex].requests.append(saved)
                selectedRequestID = saved.id
                draftRequest = saved
            }
        } else {
            let collection = HTTPCollectionItem(name: "Default Collection", requests: [draftRequest])
            updated.collections.append(collection)
            selectedCollectionID = collection.id
            selectedRequestID = draftRequest.id
        }
        model.saveHTTPClientWorkspaceState(updated)
        model.showNotification("Saved HTTP request")
    }

    private func sendActiveRequest() {
        guard let capability = model.httpClientCapability else { return }
        cancelActiveRequest()
        let requestSnapshot = draftRequest
        let envSnapshot = activeEnvironment
        let proxySnapshot = workspaceState.proxyURL
        let opID = "http-send-\(UUID().uuidString)"
        activeOperationID = opID
        isSending = true
        lastErrorMessage = nil

        activeTask = Task { @MainActor in
            defer {
                if activeOperationID == opID {
                    isSending = false
                    activeOperationID = nil
                    activeTask = nil
                }
            }
            do {
                let response = try await capability.execute(
                    request: requestSnapshot,
                    environment: envSnapshot,
                    extraVariables: [:],
                    proxyURL: proxySnapshot,
                    operationID: opID
                )
                guard !Task.isCancelled else { return }
                lastResponse = response
                lastErrorMessage = nil
                var updated = model.httpClientWorkspaceState
                let entry = HTTPHistoryEntry(
                    request: requestSnapshot,
                    status: response.status,
                    totalMs: response.timing.totalMs
                )
                updated.history.insert(entry, at: 0)
                if !response.extractedVariables.isEmpty {
                    mergeExtractedVariables(response.extractedVariables, into: &updated)
                }
                model.saveHTTPClientWorkspaceState(updated)
            } catch {
                guard !Task.isCancelled else { return }
                lastErrorMessage = error.localizedDescription
                var updated = model.httpClientWorkspaceState
                updated.history.insert(
                    HTTPHistoryEntry(request: requestSnapshot, errorMessage: error.localizedDescription),
                    at: 0
                )
                model.saveHTTPClientWorkspaceState(updated)
            }
        }
    }

    private func cancelActiveRequest() {
        activeTask?.cancel()
        activeTask = nil
        if let opID = activeOperationID {
            model.httpClientCapability?.cancel(operationID: opID)
        }
        activeOperationID = nil
        isSending = false
    }

    private func mergeExtractedVariables(
        _ variables: [String: String],
        into state: inout HTTPClientWorkspaceState
    ) {
        guard !variables.isEmpty else { return }
        let envIndex: Int
        if let activeID = state.activeEnvironmentID,
           let existing = state.environments.firstIndex(where: { $0.id == activeID }) {
            envIndex = existing
        } else if !state.environments.isEmpty {
            envIndex = 0
            state.activeEnvironmentID = state.environments[0].id
        } else {
            let env = HTTPEnvironmentItem(name: "Default")
            state.environments.append(env)
            state.activeEnvironmentID = env.id
            envIndex = 0
        }
        for (key, value) in variables {
            if let varIndex = state.environments[envIndex].variables.firstIndex(where: { $0.key == key }) {
                state.environments[envIndex].variables[varIndex].value = value
                state.environments[envIndex].variables[varIndex].enabled = true
            } else {
                state.environments[envIndex].variables.append(
                    HTTPEnvironmentVariable(key: key, value: value, isSecret: false, enabled: true)
                )
            }
        }
    }

    private func performImport() {
        guard let capability = model.httpClientCapability else { return }
        let raw = importText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            importError = "Paste content to import."
            return
        }
        Task { @MainActor in
            do {
                var updated = model.httpClientWorkspaceState
                switch importMode {
                case .curl:
                    let request = try await capability.importCURL(command: raw)
                    if let colID = selectedCollectionID,
                       let idx = updated.collections.firstIndex(where: { $0.id == colID }) {
                        updated.collections[idx].requests.append(request)
                    } else {
                        let col = HTTPCollectionItem(name: "Imported cURL", requests: [request])
                        updated.collections.insert(col, at: 0)
                        selectedCollectionID = col.id
                    }
                    selectedRequestID = request.id
                    draftRequest = request
                case .postman:
                    let imported = try await capability.importPostmanCollection(json: raw)
                    let col = HTTPCollectionItem(name: imported.name, requests: imported.requests)
                    updated.collections.insert(col, at: 0)
                    mergeExtractedVariables(imported.variables, into: &updated)
                    selectedCollectionID = col.id
                    if let first = col.requests.first {
                        selectedRequestID = first.id
                        draftRequest = first
                    }
                case .httpFile:
                    let parsed = try await capability.parseHTTPFile(content: raw)
                    let col = HTTPCollectionItem(name: "Imported .http", requests: parsed.requests)
                    updated.collections.insert(col, at: 0)
                    mergeExtractedVariables(parsed.variables, into: &updated)
                    selectedCollectionID = col.id
                    if let first = col.requests.first {
                        selectedRequestID = first.id
                        draftRequest = first
                    }
                }
                model.saveHTTPClientWorkspaceState(updated)
                importText = ""
                importError = nil
                isImportSheetPresented = false
                model.showNotification("Imported HTTP requests")
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func copyActiveRequestAsCURL() {
        copyRequestAsCURL(draftRequest)
    }

    private func copyRequestAsCURL(_ request: HTTPRequestItem) {
        guard let capability = model.httpClientCapability else { return }
        let env = activeEnvironment
        Task { @MainActor in
            do {
                let curl = try await capability.exportCURL(request: request, environment: env)
                model.platformUI.copyToClipboard(curl)
                model.showNotification("Copied cURL command")
            } catch {
                model.showNotification(error.localizedDescription)
            }
        }
    }

    private func exportSelectedCollectionToPostman() {
        guard let collection = selectedCollection else { return }
        exportCollectionToPostman(collection)
    }

    private func exportCollectionToPostman(_ collection: HTTPCollectionItem) {
        guard let capability = model.httpClientCapability else { return }
        Task { @MainActor in
            do {
                let json = try await capability.exportPostmanCollection(name: collection.name, requests: collection.requests)
                model.platformUI.copyToClipboard(json)
                model.showNotification("Copied Postman v2.1 JSON for \(collection.name)")
            } catch {
                model.showNotification(error.localizedDescription)
            }
        }
    }

    private func activationErrorView(_ error: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 24))
                .foregroundStyle(MacIDEATheme.warning)
            Text(error)
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
            Button("Retry") {
                Task { _ = await model.activateHTTPClientModule() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func badgeCount(for tab: HTTPClientRequestTab) -> Int? {
        switch tab {
        case .params: draftRequest.queryParams.filter { $0.enabled && !$0.key.isEmpty }.count
        case .headers: draftRequest.headers.filter { $0.enabled && !$0.key.isEmpty }.count
        case .tests: draftRequest.assertions.count + draftRequest.extractions.count
        default: nil
        }
    }

    private func responseBadgeCount(for tab: HTTPClientResponseTab, response: HTTPResponseSnapshot) -> Int? {
        switch tab {
        case .headers: response.headers.count
        case .cookies: response.cookies.count
        case .assertions: response.assertionResults.count
        case .extracted: response.extractedVariables.count
        case .body: nil
        }
    }

    private func httpMethodBadge(_ method: String) -> some View {
        let color: Color = switch method.uppercased() {
        case "GET": MacIDEATheme.success
        case "POST": MacIDEATheme.warning
        case "PUT": MacIDEATheme.accent
        case "PATCH": Color.purple
        case "DELETE": Color.red
        default: MacIDEATheme.secondaryText
        }
        return Text(method.uppercased())
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .frame(width: 44, alignment: .leading)
    }

    private func statusColor(_ status: Int) -> Color {
        switch status {
        case 200..<300: MacIDEATheme.success
        case 300..<400: MacIDEATheme.accent
        case 400..<500: MacIDEATheme.warning
        default: Color.red
        }
    }

    private func prettyFormatJSON(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: pretty, encoding: .utf8)
    }
}

// MARK: - Reusable Row & Key-Value Editors

private struct HTTPAssertionRowView: View {
    @Binding var rule: HTTPAssertionRule
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Toggle("", isOn: $rule.enabled).labelsHidden().controlSize(.mini)
            Picker("", selection: $rule.kind) {
                ForEach(HTTPAssertionKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .labelsHidden()
            .frame(width: 128)
            .controlSize(.small)

            if rule.kind != .status2xx && rule.kind != .statusEquals && rule.kind != .responseTimeUnderMs && rule.kind != .bodyContains {
                TextField("$.data.id / Header", text: $rule.target)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
            }
            if rule.kind != .status2xx && rule.kind != .jsonPathExists {
                TextField("Expected", text: $rule.expected)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
            }
            Button(action: onRemove) {
                Image(systemName: "trash").font(.system(size: 10.5))
            }
            .macideaIconButton()
        }
    }
}

private struct HTTPExtractionRowView: View {
    @Binding var rule: HTTPExtractionRule
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Toggle("", isOn: $rule.enabled).labelsHidden().controlSize(.mini)
            TextField("varName", text: $rule.variableName)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11, design: .monospaced))
                .frame(width: 110)
            Picker("", selection: $rule.source) {
                ForEach(HTTPExtractionSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .labelsHidden()
            .frame(width: 100)
            .controlSize(.small)
            if rule.source != .status {
                TextField("$.token / X-Trace-Id", text: $rule.path)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
            }
            Button(action: onRemove) {
                Image(systemName: "trash").font(.system(size: 10.5))
            }
            .macideaIconButton()
        }
    }
}

private struct HTTPKeyValueRowView: View {
    @Binding var item: HTTPKeyValueItem
    let keyPlaceholder: String
    let valuePlaceholder: String
    let supportsFileToggle: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Toggle("", isOn: $item.enabled).labelsHidden().controlSize(.mini)
            TextField(keyPlaceholder, text: $item.key)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))
            TextField(valuePlaceholder, text: $item.value)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))
            if supportsFileToggle {
                Toggle("File", isOn: $item.isFile)
                    .font(.system(size: 10.5))
                    .toggleStyle(.checkbox)
            }
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 11))
            }
            .macideaIconButton()
        }
    }
}

private struct HTTPEnvironmentVariableRowView: View {
    @Binding var variable: HTTPEnvironmentVariable
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Toggle("", isOn: $variable.enabled).labelsHidden().controlSize(.mini)
            TextField("Key", text: $variable.key)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))
            if variable.isSecret {
                SecureField("Secret value", text: $variable.value)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
            } else {
                TextField("Value", text: $variable.value)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
            }
            Toggle(LocalizedStringKey("Secret"), isOn: $variable.isSecret)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .macideaIconButton()
        }
    }
}

private struct HTTPKeyValueTableEditor: View {
    @Binding var items: [HTTPKeyValueItem]
    let keyPlaceholder: String
    let valuePlaceholder: String
    let supportsFileToggle: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach($items) { itemBinding in
                        HTTPKeyValueRowView(
                            item: itemBinding,
                            keyPlaceholder: keyPlaceholder,
                            valuePlaceholder: valuePlaceholder,
                            supportsFileToggle: supportsFileToggle
                        ) {
                            let targetID = itemBinding.wrappedValue.id
                            items.removeAll { $0.id == targetID }
                        }
                    }
                    HStack {
                        Button {
                            items.append(HTTPKeyValueItem())
                        } label: {
                            Label("Add Row", systemImage: "plus")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        Spacer()
                    }
                }
                .padding(8)
            }
        }
    }
}

// MARK: - Environments & Secrets Sheet

private struct HTTPClientEnvironmentsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var environments: [HTTPEnvironmentItem]
    @State private var selectedEnvID: UUID?
    @State private var activeEnvID: UUID?
    let onSave: ([HTTPEnvironmentItem], UUID?) -> Void

    init(
        environments: [HTTPEnvironmentItem],
        activeEnvironmentID: UUID?,
        onSave: @escaping ([HTTPEnvironmentItem], UUID?) -> Void
    ) {
        _environments = State(initialValue: environments)
        _selectedEnvID = State(initialValue: activeEnvironmentID ?? environments.first?.id)
        _activeEnvID = State(initialValue: activeEnvironmentID)
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(LocalizedStringKey("Environments"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Add Environment") {
                    let env = HTTPEnvironmentItem(name: "Env \(environments.count + 1)")
                    environments.append(env)
                    selectedEnvID = env.id
                    if activeEnvID == nil { activeEnvID = env.id }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
            Divider()

            HStack(spacing: 0) {
                List(selection: $selectedEnvID) {
                    ForEach(environments) { env in
                        HStack {
                            Text(env.name)
                            Spacer()
                            if env.id == activeEnvID {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(MacIDEATheme.accent)
                            }
                        }
                        .tag(env.id)
                    }
                }
                .frame(width: 170)

                Divider()

                if let index = environments.firstIndex(where: { $0.id == selectedEnvID }) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            TextField("Environment Name", text: $environments[index].name)
                                .textFieldStyle(.roundedBorder)
                            Button("Set Active") {
                                activeEnvID = environments[index].id
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(activeEnvID == environments[index].id)
                            if environments.count > 1 {
                                Button(role: .destructive) {
                                    let removedID = environments[index].id
                                    environments.remove(at: index)
                                    if activeEnvID == removedID { activeEnvID = environments.first?.id }
                                    selectedEnvID = environments.first?.id
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        ScrollView {
                            LazyVStack(spacing: 6) {
                                let envID = environments[index].id
                                ForEach($environments[index].variables) { variableBinding in
                                    HTTPEnvironmentVariableRowView(variable: variableBinding) {
                                        let targetID = variableBinding.wrappedValue.id
                                        if let currentIndex = environments.firstIndex(where: { $0.id == envID }) {
                                            environments[currentIndex].variables.removeAll { $0.id == targetID }
                                        }
                                    }
                                }
                                HStack {
                                    Button {
                                        environments[index].variables.append(HTTPEnvironmentVariable())
                                    } label: {
                                        Label("Add Variable", systemImage: "plus")
                                            .font(.system(size: 11.5))
                                    }
                                    .buttonStyle(.borderless)
                                    Spacer()
                                }
                            }
                        }
                        Text("Secret variables are persisted exclusively in MacIDEA secure storage and stripped from workspace JSON.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                    }
                    .padding(12)
                } else {
                    Spacer()
                }
            }

            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.bordered)
                Button("Save") {
                    onSave(environments, activeEnvID)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(MacIDEATheme.accent)
            }
            .padding(12)
        }
        .frame(width: 680, height: 420)
    }
}

// MARK: - Import Sheet (.http / Postman v2.1 / cURL)

private struct HTTPClientImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var mode: HTTPClientImportMode
    @Binding var text: String
    @Binding var errorMessage: String?
    let onImport: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedStringKey("Import…"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Picker("", selection: $mode) {
                    ForEach(HTTPClientImportMode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 300)
            }

            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(MacIDEATheme.divider, lineWidth: 1))

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.red)
            }

            HStack {
                Button("Load File…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url,
                       let loaded = try? String(contentsOf: url, encoding: .utf8) {
                        text = loaded
                        let ext = url.pathExtension.lowercased()
                        if ext == "json" { mode = .postman }
                        else if ext == "http" || ext == "rest" { mode = .httpFile }
                    }
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.bordered)
                Button("Import") { onImport() }
                    .buttonStyle(.borderedProminent)
                    .tint(MacIDEATheme.accent)
            }
        }
        .padding(14)
        .frame(width: 580, height: 380)
    }
}
