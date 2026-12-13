version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

flutter build macos --release -t lib/src/main.dart \
&& hdiutil create -size 150m -fs HFS+ -volname JHenTai-Babel JHenTai-Babel.dmg \
&& hdiutil attach JHenTai-Babel.dmg \
&& cp -R build/macos/Build/Products/Release/JHenTai-Babel.app /Volumes/JHenTai-Babel \
&& pkgbuild --install-location /Applications/JHenTai-Babel.app --identifier top.jtmonster.jhentai --version ${version} --root /Volumes/JHenTai-Babel/JHenTai-Babel.app build/macos/JHenTai-Babel-${version}.pkg \
&& hdiutil detach /Volumes/JHenTai-Babel
