#!/usr/bin/env ruby

root = File.expand_path("..", __dir__)
cask_path = File.join(root, "Casks", "macidea.rb")
version = ENV.fetch("MACIDEA_VERSION")
arm_sha = ENV.fetch("MACIDEA_ARM64_SHA256").downcase
intel_sha = ENV.fetch("MACIDEA_X86_64_SHA256").downcase

abort "Invalid release version" unless version.match?(/\A\d+\.\d+\.\d+\z/)
abort "Invalid arm64 SHA256" unless arm_sha.match?(/\A[0-9a-f]{64}\z/)
abort "Invalid x86_64 SHA256" unless intel_sha.match?(/\A[0-9a-f]{64}\z/)

contents = File.read(cask_path)
version_pattern = /^  version "([^"]+)"$/
match = contents.match(version_pattern)
abort "Could not find the Cask version" unless match
current_version = match[1]
if Gem::Version.new(version) < Gem::Version.new(current_version)
  warn "Skipping Cask downgrade from #{current_version} to #{version}"
  exit 0
end
updated = contents.sub(version_pattern, %(  version "#{version}"))

sha_pattern = /^  sha256 arm:\s+"[0-9a-f]{64}",\n         intel:\s+"[0-9a-f]{64}"$/
abort "Could not find the Cask checksums" unless updated.match?(sha_pattern)
replacement = %(  sha256 arm:   "#{arm_sha}",\n         intel: "#{intel_sha}")
updated_again = updated.sub(sha_pattern, replacement)

File.write(cask_path, updated_again) if updated_again != contents
