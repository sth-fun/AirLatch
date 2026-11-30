cask "airlatch" do
  version "0.1.0"
  sha256 "REPLACE_WITH_RELEASE_DMG_SHA256"

  url "https://github.com/OWNER/AirLatch/releases/download/v#{version}/AirLatchMac-#{version}.dmg"
  name "AirLatch"
  desc "Zero-cloud Bluetooth LE proximity lock and unlock utility for macOS and iOS"
  homepage "https://github.com/OWNER/AirLatch"

  depends_on macos: ">= :sonoma"

  app "AirLatchMac.app"

  zap trash: [
    "~/Library/Preferences/app.sthfun.airlatch.mac.plist",
    "~/Library/Caches/app.sthfun.airlatch.mac",
  ]
end
