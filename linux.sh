version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

flutter build linux --release -t lib/src/main.dart \
&& mkdir ~/Desktop/JHenTai-Babel_${version} \
&& cp -r build/linux/x64/release/bundle/* ~/Desktop/JHenTai-Babel_${version}/ \
&& cd ~/Desktop \
&& zip -ro JHenTai-Babel_${version}.zip JHenTai-Babel_${version} \
&& rm -rf ~/Desktop/JHenTai-Babel_${version}
