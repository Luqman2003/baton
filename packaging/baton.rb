class Baton < Formula
  desc "Pass a Magic Keyboard, Trackpad or Mouse between Macs without a cable"
  homepage "https://github.com/Luqman2003/baton"
  url "https://github.com/Luqman2003/baton/archive/refs/tags/v@VERSION@.tar.gz"
  sha256 "@SHA256@"
  license "MIT"

  depends_on macos: :ventura
  uses_from_macos "swift" => :build

  def install
    ENV["SWIFT_BUILD_FLAGS"] = "--disable-sandbox"
    system "./build-app.sh", prefix, version.to_s
  end

  # Baton exits with an error when an upgrade removes the version that's running,
  # so launchd starts the new one. Quitting from the menu is a clean exit.
  service do
    run opt_prefix/"Baton.app/Contents/MacOS/baton"
    keep_alive successful_exit: false
    process_type :interactive
  end

  test do
    assert_match "baton take", shell_output("#{prefix}/Baton.app/Contents/MacOS/baton help 2>&1", 1)
  end
end
