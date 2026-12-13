version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

flutter build windows -t lib/src/main.dart \
&& cp -r build/windows/x64/runner/Release/ ~/Desktop/JHenTai-Babel_${version}_windows/ \
&& cd ~/Desktop \
&& zip -ro JHenTai-Babel_${version}_windows.zip JHenTai-Babel_${version}_windows \
&& rm -rf JHenTai-Babel_${version}_windows
