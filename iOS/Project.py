import plistlib as pl,sys,copy
from pathlib import Path
def write(name,v):Path(name).write_bytes(pl.dumps(v))
def make_project(team='',provider=True,icon='EinkSend.icon'):
 p=pl.loads(Path('Base.plist').read_bytes());o=p['objects']
 def k(i):return '%024X'%i
 def add(isa,**kw):
  key=k(100+len(o));o[key]=dict(isa=isa,**kw);return key
 def ref(name):
  f=add('PBXFileReference',lastKnownFileType='sourcecode.swift',path=name,sourceTree='<group>')
  o[k(2)]['children'].append(f);return f
 def source(f):return add('PBXBuildFile',fileRef=f)
 config=add('PBXFileReference',lastKnownFileType='text.xcconfig',path='Signing.xcconfig',sourceTree='<group>')
 o[k(2)]['children'].append(config)
 app=o[k(4)]
 for i in [22,23]:
  s=o[k(i)]['buildSettings'];s.update(CURRENT_PROJECT_VERSION='173',CODE_SIGN_ENTITLEMENTS='Shared.entitlements')
  if team:s['DEVELOPMENT_TEAM']=team
  if provider:s['SWIFT_ACTIVE_COMPILATION_CONDITIONS']='$(inherited) ES_FILES'
 bundle='$(EINKSEND_ID)'
 for i in [22,23]:
  settings=o[k(i)]['buildSettings']
  settings['PRODUCT_BUNDLE_IDENTIFIER']=bundle
  o[k(i)]['baseConfigurationReference']=config
 write('Shared.entitlements',{'keychain-access-groups':['$(AppIdentifierPrefix)'+bundle]})
 core=ref('Core.swift');o[k(9)]['files'].append(source(core))
 embed=add('PBXCopyFilesBuildPhase',buildActionMask=2147483647,dstPath='',dstSubfolderSpec=13,files=[],name='Embed App Extensions',runOnlyForDeploymentPostprocessing=0)
 app['buildPhases'].append(embed)
 info=pl.loads(Path('Info.plist').read_bytes());info['CFBundleShortVersionString']='1.0'
 write('Info.plist',info)
 for name in (['Share','Files'] if provider else ['Share']):
  share=name=='Share'
  extinfo={a:b for a,b in info.items() if a.startswith(('CFBundle','NSBonjour','NSLocal','NSAppTransport'))}
  extinfo.update(CFBundleDisplayName='EinkSend',CFBundlePackageType='XPC!')
  ext=dict(NSExtensionPointIdentifier='com.apple.share-services' if share else 'com.apple.fileprovider-nonui',NSExtensionPrincipalClass='$(PRODUCT_MODULE_NAME).'+name+'Extension')
  if share:ext['NSExtensionAttributes']=dict(NSExtensionActivationRule=dict(NSExtensionActivationSupportsFileWithMaxCount=20,NSExtensionActivationSupportsImageWithMaxCount=20,NSExtensionActivationSupportsMovieWithMaxCount=20))
  else:ext.update(NSExtensionFileProviderSupportsEnumeration=True)
  extinfo['NSExtension']=ext;write(name+'.plist',extinfo)
  product=add('PBXFileReference',explicitFileType='wrapper.app-extension',path=name+'.appex',sourceTree='BUILT_PRODUCTS_DIR')
  o[k(3)]['children'].append(product)
  configs=[]
  for i in [22,23]:
   s=copy.deepcopy(o[k(i)]['buildSettings'])
   s.update(APPLICATION_EXTENSION_API_ONLY='YES',SKIP_INSTALL='YES',PRODUCT_BUNDLE_IDENTIFIER=bundle+'.'+name.lower(),PRODUCT_NAME=name,INFOPLIST_FILE=name+'.plist',SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) ES_EXTENSION')
   configs.append(add('XCBuildConfiguration',name=o[k(i)]['name'],baseConfigurationReference=config,buildSettings=s))
  cl=add('XCConfigurationList',buildConfigurations=configs,defaultConfigurationIsVisible=0,defaultConfigurationName='Release')
  phase=add('PBXSourcesBuildPhase',buildActionMask=2147483647,files=[source(core),source(ref(name+'.swift'))],runOnlyForDeploymentPostprocessing=0)
  target=add('PBXNativeTarget',name=name,productName=name,productReference=product,productType='com.apple.product-type.app-extension',buildConfigurationList=cl,buildPhases=[phase],dependencies=[],buildRules=[])
  o[k(1)]['targets'].append(target)
  proxy=add('PBXContainerItemProxy',containerPortal=k(1),proxyType=1,remoteGlobalIDString=target,remoteInfo=name)
  app['dependencies'].append(add('PBXTargetDependency',target=target,targetProxy=proxy))
  o[embed]['files'].append(add('PBXBuildFile',fileRef=product,settings=dict(ATTRIBUTES=['RemoveHeadersOnCopy'])))
 asset=add('PBXFileReference',lastKnownFileType=('folder.iconcomposer.icon' if icon.endswith('.icon') else 'folder.assetcatalog'),path=icon,sourceTree='<group>')
 o[k(2)]['children'].append(asset)
 app['buildPhases'].append(add('PBXResourcesBuildPhase',buildActionMask=2147483647,files=[source(asset)],runOnlyForDeploymentPostprocessing=0))
 for i in [22,23]:o[k(i)]['buildSettings']['ASSETCATALOG_COMPILER_APPICON_NAME']='EinkSend'
 return p
def generate(team='',provider=True,icon='EinkSend.icon'):
 write('EinkSend.xcodeproj/project.pbxproj',make_project(team,provider,icon))
if __name__=='__main__':
 from Icons import select_icon
 generate(icon='EinkSend.icon' if '--native' in sys.argv else select_icon())
