cask "airlatch" do
  version "1.0.0,18"
  sha256 "REPLACE_WITH_RELEASE_DMG_SHA256"

  url "https://github.com/sth-fun/AirLatch/releases/download/v#{version.csv.first}/AirLatch-v#{version.csv.first}-build#{version.csv.second}-macos.dmg"
  name "AirLatch"
  desc "Zero-cloud Bluetooth LE proximity lock and unlock utility for macOS and iOS"
  homepage "https://airlatch.sthfun.app"

  depends_on macos: ">= :sonoma"

  app "AirLatchMac.app"

  zap trash: [
    "~/Library/Preferences/app.sthfun.airlatch.mac.plist",
    "~/Library/Caches/app.sthfun.airlatch.mac",
  ]
end
