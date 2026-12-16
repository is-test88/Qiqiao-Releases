import os
import runpy
app=os.path.realpath(defines.get('app', 'dist/七巧.app'))
runpy.run_path("scripts/release_signing.py")["verify_signature"](app, local=defines.get("local") == "1")
files=[app,os.path.abspath("安装说明.pdf")]
symlinks={"Applications":"/Applications"}
background=os.path.abspath("assets/installer.tiff")
icon=app+"/Contents/Resources/Clay.icns"
icon_locations={"七巧.app":(148,179),"Applications":(532,179),"安装说明.pdf":(340,315)}
window_rect=((160,120),(680,563))
icon_size=108
text_size=14
show_toolbar=show_status_bar=show_pathbar=show_sidebar=False
default_view='icon-view'
filesystem='APFS'
format='UDZO'
size='160M'
