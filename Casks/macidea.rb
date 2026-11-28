cask "macidea" do
  arch arm: "arm64", intel: "x86_64"

  version "0.1.0"
  sha256 arm:   "c9330b8bca6a82978212bf588525fe538b7ca70bfc8bdb3a46907f1d7c93722e",
         intel: "c58a9827b3d15b636b6888e11e3f05d9b82477dc9b2a16ecb39f13fa5e0bb914"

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
