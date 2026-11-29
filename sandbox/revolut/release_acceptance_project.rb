# Create independent Release acceptance target(s) in a disposable project copy.
# The production project and its complete unit/UI test targets are never edited.
require 'fileutils'
require 'pathname'
require 'xcodeproj'

source, stage, suffix = ARGV.map { |value| value.to_s }
abort 'Invalid QA directory or run identifier' unless File.directory?(source) &&
  File.directory?(stage) && Dir.empty?(stage) && suffix.match?(/\A[a-z0-9]+\z/)
source, stage = [source, stage].map { |p| File.expand_path(p) }
ios = File.join(source, 'ios')
project_name = 'CryptoSavingsTracker.xcodeproj'
FileUtils.cp_r(File.join(ios, project_name), stage)
%w[CryptoSavingsTracker CryptoSavingsTrackerTests CryptoSavingsTrackerUITests Config Config.release.plist scripts
   CryptoSavingsTrackerTests.xctestplan CryptoSavingsTrackerUITests.xctestplan].each do |item|
  FileUtils.ln_s(File.join(ios, item), File.join(stage, item))
end

project = Xcodeproj::Project.open(File.join(stage, project_name))
app = project.targets.find { |t| t.name == 'CryptoSavingsTracker' }
qa_id = "xax.CryptoSavingsTracker.ReleaseQA.#{suffix}"
# The ordinary CloudKit startup has a container entitlement; allocate an independent,
# unprovisioned QA container so CKContainer.default() can never resolve the owner's store.
Xcodeproj::Plist.write_to_path({
  'com.apple.developer.icloud-container-identifiers' => ["iCloud.#{qa_id}"],
  'com.apple.developer.icloud-services' => ['CloudKit'],
  'aps-environment' => 'development'
}, File.join(stage, 'ReleaseQA.entitlements'))
Xcodeproj::Plist.write_to_path({
  'com.apple.security.app-sandbox' => true,
  'com.apple.security.network.client' => true
}, File.join(stage, 'ReleaseQAMac.entitlements'))
app.build_configurations.each do |cfg|
  cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = qa_id
  # The fixture cannot receive the owner's private CloudKit container.
  cfg.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'ReleaseQA.entitlements'
  cfg.build_settings['CODE_SIGN_ENTITLEMENTS[sdk=macosx*]'] = 'ReleaseQAMac.entitlements'
end
group = project.main_group.new_group('Release acceptance sources')
[['ReleaseFixture', :unit_test_bundle, 'CryptoSavingsTrackerTests', 'RevolutReleaseIsolationTests.swift'],
 ['ReleaseEditorUI', :ui_test_bundle, 'CryptoSavingsTrackerUITests', 'RevolutReleaseEditorUITests.swift']].each do |name,type,original,filename|
  existing = project.targets.find { |t| t.name == original }.build_configurations.find { |c| c.name == 'Release' }
  target = project.new_target(type, name, :ios, '18.0')
  source_ref = group.new_file(File.join(ios, original, filename))
  target.source_build_phase.add_file_reference(source_ref)
  target.add_dependency(app)
  target.build_configurations.each do |cfg|
    cfg.build_settings = existing.build_settings.dup
    cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = "#{qa_id}.#{name}"
    cfg.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'CST_RELEASE_ACCEPTANCE'
    cfg.build_settings['CODE_SIGN_ENTITLEMENTS'] = ''
    cfg.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '18.0'
  end
  scheme = Xcodeproj::XCScheme.new
  scheme.add_build_target(app)
  scheme.add_test_target(target)
  scheme.set_launch_target(app)
  scheme.test_action.build_configuration = 'Release'
  scheme.save_as(project.path, name)
end
project.save
puts qa_id
