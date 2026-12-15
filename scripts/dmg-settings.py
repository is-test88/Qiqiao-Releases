import os
app=os.path.realpath('dist/七巧.app')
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
