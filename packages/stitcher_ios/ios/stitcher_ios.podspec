#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint stitcher_ios.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'stitcher_ios'
  s.version          = '0.1.0'
  s.summary          = 'iOS Photos adapter for Stitcher'
  s.description      = <<-DESC
Foreground PHPicker adapter and Photos intake boundary for Stitcher on iOS.
                       DESC
  s.homepage         = 'https://github.com/fs10102020/stitcher'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = { 'Cross-Platform Stitch contributors' => 'https://github.com/fs10102020/stitcher' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency       'Flutter'
  s.platform         = :ios, '14.0'
  s.frameworks       = 'PhotosUI', 'UniformTypeIdentifiers'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version    = '5.0'
end
