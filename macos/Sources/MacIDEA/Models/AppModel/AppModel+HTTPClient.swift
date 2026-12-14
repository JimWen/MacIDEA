import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI

struct HTTPClientIncomingImport: Identifiable, Equatable {
    let id = UUID()
    let collectionName: String
    let variables: [String: String]
    let requests: [HTTPRequestItem]
}

@MainActor
extension AppModel {
    var isHTTPClientAvailable: Bool {
        services.moduleRuntime.offersContribution("tool.http-client.workbench", at: .rightSidebar)
    }

    var isHTTPClientToolWindowSelected: Bool {
        isHTTPClientVisible && isHTTPClientAvailable
    }

    func toggleHTTPClient() {
        guard isHTTPClientAvailable else { return }
        isHTTPClientVisible.toggle()
        if isHTTPClientVisible {
            isGoVisible = false
            isCargoVisible = false
            isAIAgentVisible = false
            Task { [weak self] in
                await self?.activateHTTPClientModule()
            }
        }
    }

    @discardableResult
    func activateHTTPClientModule() async -> (any HTTPClientToolCapability)? {
        if let existingTask = httpClientActivationTask {
            await existingTask.value
            return httpClientCapability
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.awaitModuleRuntimeShutdown()
            let workspaceKey = self.workspaceURL?.standardizedFileURL.path ?? "__global__"
            if let capability = self.httpClientCapability {
                if self.httpClientLoadedWorkspaceKey != workspaceKey {
                    self.httpClientWorkspaceState = capability.loadWorkspaceState(workspaceURL: self.workspaceURL)
                    self.httpClientLoadedWorkspaceKey = workspaceKey
                }
                return
            }
            self.isHTTPClientActivating = true
            self.httpClientActivationError = nil
            defer {
                self.isHTTPClientActivating = false
                self.httpClientActivationTask = nil
                self.scheduleObjectWillChangeRelay()
            }
            do {
                let value = try await self.services.moduleRuntime.activateCapability(.httpClientTool)
                guard let capability = value as? any HTTPClientToolCapability else {
                    self.httpClientActivationError = "HTTP Client plugin is unavailable."
                    return
                }
                self.cacheModuleCapability(capability, id: .httpClientTool, moduleID: .httpClient)
                self.httpClientWorkspaceState = capability.loadWorkspaceState(workspaceURL: self.workspaceURL)
                self.httpClientLoadedWorkspaceKey = workspaceKey
            } catch {
                self.httpClientActivationError = error.localizedDescription
                self.showNotification(error.localizedDescription)
            }
        }
        httpClientActivationTask = task
        await task.value
        return httpClientCapability
    }

    func saveHTTPClientWorkspaceState(_ state: HTTPClientWorkspaceState) {
        httpClientWorkspaceState = state
        httpClientCapability?.saveWorkspaceState(state, workspaceURL: workspaceURL)
    }

    func openHTTPFileInClient(url: URL, content: String) {
        guard isHTTPClientAvailable else {
            showNotification("Enable the HTTP Client plugin to run .http files.")
            return
        }
        let targetZone = dockZone(for: .httpClient, defaultZone: .rightTop)
        if targetZone == .rightTop {
            isHTTPClientVisible = true
            isGoVisible = false
            isCargoVisible = false
            isAIAgentVisible = false
        } else {
            workbenchDockFeature.setActiveCustomTool(.httpClient, in: targetZone)
            scheduleObjectWillChangeRelay()
        }
        let fileName = url.deletingPathExtension().lastPathComponent
        Task { [weak self] in
            guard let self, let capability = await self.activateHTTPClientModule() else { return }
            do {
                let parsed = try await capability.parseHTTPFile(content: content)
                guard !parsed.requests.isEmpty else {
                    self.showNotification("No HTTP requests found in \(url.lastPathComponent).")
                    return
                }
                self.httpClientIncomingImport = HTTPClientIncomingImport(
                    collectionName: fileName.isEmpty ? url.lastPathComponent : fileName,
                    variables: parsed.variables,
                    requests: parsed.requests
                )
            } catch {
                self.showNotification(error.localizedDescription)
            }
        }
    }

    func invalidateHTTPClientWorkspace() {
        httpClientActivationTask?.cancel()
        httpClientActivationTask = nil
        httpClientLoadedWorkspaceKey = nil
        httpClientActivationError = nil
        httpClientIncomingImport = nil
        httpClientWorkspaceState = .defaultStarter()
        isHTTPClientVisible = false
    }

    func handleHTTPClientModuleEvent(_ event: ModuleEvent) {
        guard event.source == .httpClient else { return }
        let retired = event.name == "module.sleeping" || event.name == "module.shutdown"
        let unavailable = event.name == ModuleEvent.stateChangedName
            && moduleSnapshots.first(where: { $0.manifest.id == .httpClient })?.state == .disabled
        guard retired || unavailable else { return }
        httpClientActivationTask?.cancel()
        httpClientActivationTask = nil
        httpClientLoadedWorkspaceKey = nil
        httpClientWorkspaceState = .defaultStarter()
        httpClientIncomingImport = nil
        isHTTPClientVisible = false
        httpClientActivationError = nil
    }
}
