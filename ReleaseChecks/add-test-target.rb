# Only operate on the throwaway copy created by run.sh.
abort unless File.realpath(Dir.pwd) == File.realpath(ENV.fetch('TEST_WORKSPACE'))
require 'xcodeproj'
p=Xcodeproj::Project.open('MacroScan.xcodeproj')
app=p.targets.find{|t| t.name=='MacroScan'}
app.build_configurations.each{|c| c.build_settings['PRODUCT_BUNDLE_IDENTIFIER']=ENV.fetch('TEST_APP_ID')}
t=p.new_target(:unit_test_bundle,'Checks',:ios,'16.4')
t.add_dependency(app)
t.build_configurations.each do |c|
 c.build_settings.merge!({'PRODUCT_BUNDLE_IDENTIFIER'=>ENV.fetch('TEST_APP_ID') + '.tests' ,'SWIFT_VERSION'=>'5.0','GENERATE_INFOPLIST_FILE'=>'YES','TEST_HOST'=>'$(BUILT_PRODUCTS_DIR)/MacroScan.app/MacroScan','BUNDLE_LOADER'=>'$(TEST_HOST)','CODE_SIGN_STYLE'=>'Automatic','TARGETED_DEVICE_FAMILY'=>'1','SUPPORTED_PLATFORMS'=>'iphonesimulator','LD_RUNPATH_SEARCH_PATHS'=>'$(inherited) @executable_path/Frameworks @loader_path/Frameworks'})
end
t.add_file_references([p.main_group.new_file("Checks.swift")])
f=p.main_group.new_file("MacroScan/MacroScan.storekit")
t.resources_build_phase.add_file_reference(f)
app.resources_build_phase.add_file_reference(f)
p.save
s='MacroScan.xcodeproj/xcshareddata/xcschemes/MacroScan.xcscheme'
File.write(s,File.read(s).sub('<Testables>',%Q{<Testables><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="#{t.uuid}" BuildableName="Checks.xctest" BlueprintName="Checks" ReferencedContainer="container:MacroScan.xcodeproj"/></TestableReference>}))
File.write(s, File.read(s).sub('</TestAction>',%Q{<StoreKitConfigurationFileReference identifier="../../MacroScan/MacroScan.storekit"/></TestAction>}))
