cask "macidea" do
  arch arm: "arm64", intel: "x86_64"

  version "0.4.1"
  sha256 arm:   "5a9e5b42ddc31a5ba2f11daafa75d9b5b1a0d0137b6d07f7926ce2ded4bf2b4e",
         intel: "3f56eaaff33f9001b2fe63c6a599416721874833631c61a98ad3825e83e6bbf3"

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
