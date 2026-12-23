from pathlib import Path
import hashlib
def uid(s): return hashlib.sha1(s.encode()).hexdigest()[:24].upper()
objects={}
def obj(key, body):
    i=uid(key); objects[i]=body; return i
def q(s): return '"'+str(s).replace('\\','\\\\').replace('"','\\"')+'"'
def arr(xs): return '('+', '.join(xs)+', )' if xs else '()'
files=list(Path('Sources').rglob('*.swift'))
refs={str(p):obj('file'+str(p),'{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = '+q(p)+'; sourceTree = SOURCE_ROOT; }') for p in files}
resource_path=Path('Integrations/claude_usage.py')
resource_ref=obj('file'+str(resource_path),'{isa = PBXFileReference; lastKnownFileType = text.script.python; path = '+q(resource_path)+'; sourceTree = SOURCE_ROOT; }')
products=[]; targets=[]
for name,folder,platform in [('MacScopeHost','Mac','macosx'),('MacScope','iOS','iphoneos')]:
    prod=obj('product'+name,'{isa = PBXFileReference; explicitFileType = wrapper.application; path = '+q(name+'.app')+'; sourceTree = BUILT_PRODUCTS_DIR; }')
    products.append(prod)
    builds=[]
    for p in files:
        if p.parts[1] in ('Shared',folder):
            builds.append(obj(name+str(p),'{isa = PBXBuildFile; fileRef = '+refs[str(p)]+'; }'))
    phase=obj('phase'+name,'{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+arr(builds)+'; runOnlyForDeploymentPostprocessing = 0; }')
    fw=obj('fw'+name,'{isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }')
    phases=[phase,fw]
    if folder == 'Mac':
        resource_build=obj('claudeResourceBuild','{isa = PBXBuildFile; fileRef = '+resource_ref+'; }')
        resources=obj('claudeResources','{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = '+arr([resource_build])+'; runOnlyForDeploymentPostprocessing = 0; }')
        phases.append(resources)
    configs=[]
    for mode in ['Debug','Release']:
        settings={'PRODUCT_NAME':name,'PRODUCT_BUNDLE_IDENTIFIER':'dev.macscope.'+name.lower(),'SWIFT_VERSION':'5.0','SDKROOT':platform,'CODE_SIGN_STYLE':'Automatic','GENERATE_INFOPLIST_FILE':'NO','INFOPLIST_FILE':'Sources/'+folder+'/Info.plist','MACOSX_DEPLOYMENT_TARGET':'14.0','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SWIFT_OPTIMIZATION_LEVEL':'-Onone' if mode=='Debug' else '-O','ENABLE_APP_SANDBOX':'NO','TARGETED_DEVICE_FAMILY':'1','SUPPORTED_PLATFORMS':'macosx' if folder=='Mac' else 'iphoneos iphonesimulator'}
        configs.append(obj(name+mode,'{isa = XCBuildConfiguration; buildSettings = {'+' '.join(k+' = '+q(v)+';' for k,v in settings.items())+'}; name = '+mode+'; }'))
    cl=obj('configs'+name,'{isa = XCConfigurationList; buildConfigurations = '+arr(configs)+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }')
    targets.append(obj('target'+name,'{isa = PBXNativeTarget; buildConfigurationList = '+cl+'; buildPhases = '+arr(phases)+'; buildRules = (); dependencies = (); name = '+name+'; productName = '+name+'; productReference = '+prod+'; productType = "com.apple.product-type.application"; }'))
group=obj('group','{isa = PBXGroup; children = '+arr(list(refs.values())+[resource_ref]+products)+'; sourceTree = "<group>"; }')
configs=[obj('project'+m,'{isa = XCBuildConfiguration; buildSettings = {}; name = '+m+'; }') for m in ['Debug','Release']]
cl=obj('projectconfigs','{isa = XCConfigurationList; buildConfigurations = '+arr(configs)+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }')
root=obj('project','{isa = PBXProject; buildConfigurationList = '+cl+'; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = '+group+'; projectDirPath = ""; projectRoot = ""; targets = '+arr(targets)+'; }')
out=Path('MacScope.xcodeproj');out.mkdir(exist_ok=True)
(out/'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(k+' = '+v+';' for k,v in objects.items())+'\n}; rootObject = '+root+'; }\n')
