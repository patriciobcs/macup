import Foundation

extension InstallationDiscovery {
    func npmInstallations(existing: inout ScanResult) async -> [InstalledItem] {
        let npm = environment.executable("npm")
        let primaryResult = npm == nil ? nil : try? await environment.execute(npm ?? "", ["prefix", "-g"])
        let primary = primaryResult?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefixes = npmPrefixes(primary)
        var visited: Set<String> = []
        var items: [InstalledItem] = []
        for prefix in prefixes where !prefix.isEmpty {
            let root = environment.fileURL(prefix).resolvingSymlinksInPath()
            guard visited.insert(root.path).inserted else { continue }
            let modules = root.appendingPathComponent("lib/node_modules")
            let packages = environment.children(modules).flatMap { directory in
                directory.lastPathComponent.hasPrefix("@") ? environment.children(directory) : [directory]
            }
            let isDefault = !primary.isEmpty && root.path == environment.fileURL(primary).resolvingSymlinksInPath().path
            var outdated: [String: Any] = [:]
            var checkError: String?
            if !isDefault, !packages.isEmpty, let npm {
                do {
                    let checked = try await environment.execute(
                        npm, ["outdated", "--global", "--prefix", root.path, "--json"], timeout: 45)
                    guard let data = checked.stdout.data(using: .utf8),
                        let document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                        document["error"] == nil, checked.status == 0 || checked.status == 1
                    else { throw DiscoveryError.invalid("npm could not check this prefix") }
                    outdated = document
                } catch { checkError = error.localizedDescription }
            } else if npm == nil && !packages.isEmpty {
                checkError = "npm is missing; restore the owning runtime to manage this prefix"
            }
            if let checkError { failures.append("\(root.path): \(checkError)") }
            for package in packages {
                guard let document = environment.object(package.appendingPathComponent("package.json")),
                    let name = document["name"] as? String, let current = document["version"] as? String,
                    validNpmName(name)
                else { continue }
                let reference = await npmReference(
                    package: package, root: root, name: name, npm: npm, isDefault: isDefault)
                var item = InstalledItem(
                    manager: .npm, name: name, version: current, reference: reference,
                    note: "Current npm prefix")
                let defaultPackageIndex =
                    isDefault ? existing.packages.firstIndex { $0.manager == .npm && $0.name == name } : nil
                if isDefault {
                    // Keep the result of the configured check command for the default prefix.
                    item.latest =
                        defaultPackageIndex.map { existing.packages[$0].latest }
                        ?? (existing.reports.contains { $0.manager == .npm && $0.status == .ok } ? current : nil)
                } else {
                    let commands = npmCommands(document, name: name)
                    (item.state, item.note) = npmScope(commands, package: package, root: root)
                    item.latest = (outdated[name] as? [String: Any])?["latest"] as? String
                    if item.latest == nil, checkError == nil { item.latest = current }
                }
                item.latest = item.latest.map { $0 == "?" || Version.isNewer($0, than: current) ? $0 : current }
                if environment.owner(of: package.path) == "Homebrew" {
                    item.state = .managed
                    item.latest = nil
                    item.reference.owner = "Homebrew"
                    item.reference.update = nil
                    item.reference.remove = nil
                    item.note = "Bundled with a Homebrew formula; update its owning formula"
                } else if (try? FileManager.default.destinationOfSymbolicLink(atPath: package.path)) != nil {
                    item.state = .manual
                    item.latest = nil
                    item.reference.update = nil
                    item.note = "Linked checkout; update it through its source project"
                }
                if let index = defaultPackageIndex {
                    if item.reference.update == nil {
                        existing.packages.remove(at: index)
                    } else {
                        existing.packages[index].installed = current
                        existing.packages[index].installation = item.reference
                    }
                }
                items.append(item)
            }
        }
        existing.packages.removeAll(where: \.isNpmAlreadyCurrent)
        return items
    }

    private func npmReference(
        package: URL, root: URL, name: String, npm: String?, isDefault: Bool
    ) async -> InstallationReference {
        let action = npm.map {
            InstallationAction(
                executable: $0, arguments: ["install", "--global", "--prefix", root.path, "\(name)@latest"],
                environment: ["npm_config_prefix": root.path, "PATH": environment.variables["PATH"] ?? ""],
                manualOnly: !isDefault)
        }
        let remove = npm.map {
            InstallationAction(
                executable: $0, arguments: ["uninstall", "--global", "--prefix", root.path, name],
                environment: ["npm_config_prefix": root.path, "PATH": environment.variables["PATH"] ?? ""],
                title: "Remove")
        }
        var reference = packageReference(
            path: package, root: root, owner: "npm", name: name, action: action,
            remove: remove, isDefault: isDefault)
        reference.publicPackage = await publicNpmPackage(name, executable: npm, root: root)
        return reference
    }

    private func npmPrefixes(_ primary: String) -> [String] {
        var prefixes = [primary, environment.system("opt/homebrew").path, environment.system("usr/local").path]
        let nvm =
            environment.variables["NVM_DIR"].map { URL(fileURLWithPath: $0) }
            ?? environment.home.appendingPathComponent(".nvm")
        let data =
            environment.variables["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
            ?? environment.home.appendingPathComponent(".local/share")
        for root in [nvm.appendingPathComponent("versions/node"), data.appendingPathComponent("node")] {
            prefixes += environment.children(root).map(\.path)
        }
        if let custom = environment.variables["NPM_CONFIG_PREFIX"] ?? environment.variables["npm_config_prefix"] {
            prefixes.append(custom)
        }
        return prefixes + [
            environment.home.appendingPathComponent(".npm-global").path,
            environment.home.appendingPathComponent(".local").path,
        ]
    }

    func validNpmName(_ name: String) -> Bool {
        name.range(of: #"^(?:@[a-zA-Z0-9_.-]+/)?[a-zA-Z0-9_][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil
    }

    private func publicNpmPackage(_ name: String, executable: String?, root: URL) async -> Bool {
        guard let executable else { return false }
        let scope = name.hasPrefix("@") ? String(name.split(separator: "/")[0]) + ":registry" : "registry"
        let key = root.path + ":" + scope
        if let cached = publicNpmSources[key] { return cached }
        let result = try? await environment.execute(executable, ["config", "get", scope, "--prefix", root.path])
        let value = result?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isPublic: Bool
        if result?.status == 0, value == "undefined", scope != "registry" {
            isPublic = await publicNpmPackage("unscoped", executable: executable, root: root)
        } else {
            let url = URL(string: value)
            isPublic = result?.status == 0 && url?.scheme == "https" && url?.host == "registry.npmjs.org"
        }
        publicNpmSources[key] = isPublic
        return isPublic
    }

    private func npmCommands(_ manifest: [String: Any], name: String) -> [String: String] {
        if let declared = manifest["bin"] as? [String: String] {
            return declared
        }
        if let relative = manifest["bin"] as? String, let command = name.split(separator: "/").last {
            return [String(command): relative]
        }
        return [:]
    }

    private func npmScope(
        _ commands: [String: String], package: URL, root: URL
    ) -> (InstalledItem.State, String) {
        if commands.isEmpty {
            return (.inactive, "Outside the default npm prefix and has no command-line entry points.")
        }
        let packagePath = package.resolvingSymlinksInPath().path
        var selected: [String] = []
        var hasLink = false
        for (command, relative) in commands where !command.isEmpty && !command.contains("/") {
            let target = package.appendingPathComponent(relative).resolvingSymlinksInPath().path
            guard target.hasPrefix(packagePath + "/") else { continue }
            if let executable = environment.pathExecutable(command),
                URL(fileURLWithPath: executable).resolvingSymlinksInPath().path == target
            {
                selected.append(command)
            }
            let link = root.appendingPathComponent("bin").appendingPathComponent(command)
            if FileManager.default.isExecutableFile(atPath: link.path), link.resolvingSymlinksInPath().path == target {
                hasLink = true
            }
        }
        if !selected.isEmpty {
            return (.active, "On PATH from another npm prefix (\(selected.sorted().joined(separator: ", ")))")
        }
        if hasLink {
            return (.inactive, "MacUp’s shell PATH does not select this copy’s commands.")
        }
        return (.orphaned, "No command in this prefix points to this installation.")
    }
}
