# Template. The release workflow fills __VERSION__ and __SHA256__ and prints
# the result in the job summary; copy it to homebrew-tap/Casks/headroom.rb.
cask "headroom" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/hrvojeBencik/headroom/releases/download/v#{version}/Headroom-#{version}.dmg"
  name "Headroom"
  desc "Menu bar app that cleans developer data and moves folders to an SSD"
  homepage "https://github.com/hrvojeBencik/headroom"

  depends_on macos: ">= :sonoma"

  app "Headroom.app"

  uninstall quit: "io.github.hrvojebencik.headroom"

  zap trash: [
    "~/Library/Application Support/Headroom",
    "~/Library/Preferences/io.github.hrvojebencik.headroom.plist",
  ]
end
