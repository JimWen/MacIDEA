cask "macidea" do
  arch arm: "arm64", intel: "x86_64"

  version "0.3.0"
  sha256 arm:   "0110509206ebdb27f1c13819006b851300d85dc2ee9f7795e8c612b7e6077fc6",
         intel: "2fc759a8893912b69068d6238594ad4406acd13d6b38e7de3aff45304ee0c8cd"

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
