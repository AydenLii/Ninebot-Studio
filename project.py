"""Synchronize build inputs without regenerating signing or target settings."""
from glob import glob
from itertools import count
from pathlib import Path
import plistlib
from subprocess import check_output

project=Path('Ninebot.xcodeproj/project.pbxproj')
p=plistlib.loads(check_output(["/usr/bin/plutil","-convert","xml1","-o","-",str(project)]))
objects=p['objects']
ids=count(max(int(key,16) for key in objects)+1)
def add(isa,**kw):
    key=f'{next(ids):024X}'
    objects[key]=dict(isa=isa,**kw)
    return key

root=objects[p['rootObject']]
target=next(objects[id] for id in root['targets'] if objects[id]['name']=='Ninebot')
group=objects[root['mainGroup']]
sources=next(objects[id] for id in target['buildPhases'] if objects[id]['isa']=='PBXSourcesBuildPhase')
paths={objects[objects[id]['fileRef']].get('path') for id in sources['files']}
for path in sorted(set(glob('App/*.swift'))-paths):
    ref=add('PBXFileReference',lastKnownFileType='sourcecode.swift',path=path,sourceTree='<group>')
    group['children'].append(ref)
    sources['files'].append(add('PBXBuildFile',fileRef=ref))
resources=next(objects[id] for id in target['buildPhases'] if objects[id]['isa']=='PBXResourcesBuildPhase')
paths={objects[objects[id]['fileRef']].get('path') for id in resources['files']}
for path in sorted((set(glob('Resources/*.bin'))|set(glob('Resources/*.ntm')))-paths):
    ref=add('PBXFileReference',lastKnownFileType='file',path=path,sourceTree='<group>')
    group['children'].append(ref)
    resources['files'].append(add('PBXBuildFile',fileRef=ref))
if 'Assets.xcassets' not in paths:
    ref=add('PBXFileReference',lastKnownFileType='folder.assetcatalog',path='Assets.xcassets',sourceTree='<group>')
    group['children'].append(ref)
    resources['files'].append(add('PBXBuildFile',fileRef=ref))
for config in objects[target['buildConfigurationList']]['buildConfigurations']:
    objects[config]['buildSettings']['ASSETCATALOG_COMPILER_APPICON_NAME']='AppIcon'
project.write_bytes(plistlib.dumps(p,sort_keys=False))
