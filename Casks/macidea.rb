cask "macidea" do
  arch arm: "arm64", intel: "x86_64"

  version "0.4.0"
  sha256 arm:   "f50c609947590ad32a1625f7f28b361ccf49dcddfd31b5be29f6e7cdf6f458f4",
         intel: "b0d40acd18e322122a5ea20935b5a09265f7586ad018751b350c53e72fbecb72"

  url "https://github.com/JimWen/MacIDEA/releases/download/v#{version}/MacIDEA-#{version}-#{arch}.dmg"
  name "MacIDEA"
  desc "Lightweight native macOS IDE with AI Agent collaboration"
  homepage "https://github.com/JimWen/MacIDEA"

  livecheck do
    url :homepage
    strategy :github_latest
  end

  depends_on macos: :ventura

  app "MacIDEA.app"

  # This project tap intentionally clears quarantine after the verified download.
  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/MacIDEA.app"]
  end

  uninstall quit: "app.macidea.desktop"

  zap trash: [
    "~/Library/Application Support/MacIDEA",
    "~/Library/Preferences/app.macidea.desktop.plist",
    "~/Library/Saved Application State/app.macidea.desktop.savedState",
  ]
end
