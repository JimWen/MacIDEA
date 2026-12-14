cask "macidea" do
  arch arm: "arm64", intel: "x86_64"

  version "0.5.0"
  sha256 arm:   "6d9f7dbca2ad2069fced8904e291c59359a61698671f5682181bc4bf73ef1b17",
         intel: "aedd08c7c2b3bcf812a9e8025b4352f062faac6881817b694d87f64f26aaa7f8"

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
