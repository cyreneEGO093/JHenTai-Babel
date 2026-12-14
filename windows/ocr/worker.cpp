// SPDX-License-Identifier: GPL-3.0-only
// CPU-only PP-OCRv6 worker. stdin: verified detector, recognizer, then
// little-endian uint32 width/height and packed RGBA per tile. One JSON
// line per tile on stdout. No page paths, API credentials or network access.
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <iostream>
#include <limits>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

namespace {
using Bytes = std::vector<uint8_t>;
using Floats = std::vector<float>;
void check(bool ok) {
  if (!ok) throw std::runtime_error("Invalid OCR input");
}
Bytes readBytes(size_t count) {
  Bytes bytes(count);
  check(static_cast<bool>(std::cin.read(reinterpret_cast<char*>(bytes.data()), count)));
  return bytes;
}
struct Network {
  Ort::Session session;
  Ort::AllocatorWithDefaultOptions alloc;
  Ort::AllocatedStringPtr input, output;
  Network(const Ort::Env& env, const Ort::SessionOptions& opts, const Bytes& model)
      : session(env, model.data(), model.size(), opts),
        input(session.GetInputNameAllocated(0, alloc)),
        output(session.GetOutputNameAllocated(0, alloc)) {}
  Ort::Value run(Floats& pixels, int width, int height) {
    auto cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    const int64_t shape[]{1, 3, height, width};
    auto tensor = Ort::Value::CreateTensor<float>(cpu, pixels.data(), pixels.size(), shape, 4);
    const char* in = input.get();
    const char* out = output.get();
    auto result = session.Run(Ort::RunOptions{nullptr}, &in, &tensor, 1, &out, 1);
    return std::move(result.front());
  }
};
struct Image {
  int w, h;
  Bytes rgba;
  // Bilinear sampling with edge replication. BGR CHW in [-1,1].
  void sample(double x, double y, Floats& out, int i) const {
    x = std::clamp(x, 0., w - 1.);
    y = std::clamp(y, 0., h - 1.);
    int ix = static_cast<int>(x), iy = static_cast<int>(y);
    double fx = x - ix, fy = y - iy;
    int a = 4 * (iy * w + ix);
    int b = a + (ix + 1 < w ? 4 : 0);
    int dy = iy + 1 < h ? w * 4 : 0;
    for (int c = 0; c < 3; ++c) {
      int j = 2 - c;
      double v = ((1 - fx) * rgba[a+j] + fx * rgba[b+j]) * (1 - fy)
               + ((1 - fx) * rgba[a+dy+j] + fx * rgba[b+dy+j]) * fy;
      out[c * (out.size() / 3) + i] = static_cast<float>(v / 127.5 - 1);
    }
  }
};
struct Box {
  double left, top, right, bottom, cosine, sine, sx, sy;
  double width() const { return right - left; }
  double height() const { return bottom - top; }
  double x(double u, double v) const { return (cosine*u - sine*v) * sx; }
  double y(double u, double v) const { return (sine*u + cosine*v) * sy; }
};
// Find an oriented bounding rectangle over the boundary of a component.
// Keeping the axes within 45 degrees gives a stable reading orientation.
Box fit(const std::vector<int>& edge, int w, double sx, double sy) {
  double best = std::numeric_limits<double>::max();
  Box result{};
  for (int angle = -44; angle <= 44; angle += 2) {
    double r = angle * (3.141592653589793 / 180);
    Box t{1e6,1e6,-1e6,-1e6,std::cos(r),std::sin(r),sx,sy};
    for (int p : edge) {
      double u = (p%w)*t.cosine + (p/w)*t.sine;
      double v = (p/w)*t.cosine - (p%w)*t.sine;
      t.left = std::min(t.left, u); t.right = std::max(t.right, u);
      t.top = std::min(t.top, v); t.bottom = std::max(t.bottom, v);
    }
    double area = t.width() * t.height();
    if (area < best) { best = area; result = t; }
  }
  return result;
}
std::vector<Box> detect(const Image& im, Network& det) {
  double scale = std::min(1., 960. / std::max(im.w, im.h));
  auto side = [scale](int n) {return std::max(1, int(std::round(n*scale/32))) * 32;};
  int w = side(im.w), h = side(im.h);
  Floats plane(3*w*h);
  for (int y=0; y<h; ++y) for (int x=0; x<w; ++x)
    im.sample((x+.5)*im.w/w-.5, (y+.5)*im.h/h-.5, plane, y*w+x);
  auto out = det.run(plane, w, h);
  auto shape = out.GetTensorTypeAndShapeInfo().GetShape();
  check(shape.size()==4 && shape[0]==1 && shape[1]==1 &&
        shape[2]==h && shape[3]==w);
  const float* score = out.GetTensorData<float>();
  Bytes visited(w*h);
  std::vector<Box> boxes;
  std::vector<int> queue, edge;
  for (int start=0; start<w*h; ++start) {
    if (visited[start] || !(score[start] > .3f)) continue;
    queue.clear(); edge.clear();
    queue.push_back(start); visited[start]=1;
    double sum=0;
    for (size_t k=0; k<queue.size(); ++k) {
      int p=queue[k];
      sum+=score[p];
      bool boundary=false;
      for (int dy=-1;dy<=1;++dy) for (int dx=-1;dx<=1;++dx) {
        int x=p%w+dx, y=p/w+dy;
        if (x<0 || y<0 || x>=w || y>=h || !(score[y*w+x]>.3f)) {
          boundary=true; continue;
        }
        if (!visited[y*w+x]) { visited[y*w+x]=1; queue.push_back(y*w+x); }
      }
      if (boundary) edge.push_back(p);
    }
    if (queue.size()<6 || sum<.6*queue.size()) continue;
    Box box=fit(edge,w,double(im.w)/w,double(im.h)/h);
    if (std::min(box.width(),box.height())<2) continue;
    double pad=.75*box.width()*box.height()/(box.width()+box.height());
    box.left-=pad; box.right+=pad; box.top-=pad; box.bottom+=pad;
    boxes.push_back(box);
    if (boxes.size()>100) throw std::length_error("dense");
  }
  return boxes;
}
std::vector<std::string> dictionary(Network& rec) {
  auto key = rec.session.GetModelMetadata().LookupCustomMetadataMapAllocated("character",rec.alloc);
  check(key != nullptr);
  std::string chars(key.get());
  std::vector<std::string> dict{""};
  size_t start=0;
  for (;;) {
    size_t end=chars.find('\n',start);
    dict.push_back(chars.substr(start,end-start));
    if (end==std::string::npos) break;
    start=end+1;
  }
  dict.push_back(" ");
  return dict;
}
std::string quote(const std::string& s) {
  std::string text="\"";
  for (unsigned char c:s) {
    if (c=='"' || c=='\\') text+='\\';
    if (c>=32) text+=static_cast<char>(c);
  }
  return text+"\"";
}
std::string page(const Image& im, Network& det, Network& rec,
                 const std::vector<std::string>& dict) {
  const auto boxes=detect(im,det);
  std::ostringstream rows;
  rows.precision(10);
  rows << '[';
  bool first=true;
  for (const Box& b:boxes) {
    double w=b.width()*b.sx, h=b.height()*b.sy;
    bool vertical=h>=1.5*w;
    int width=std::clamp(int(std::ceil(48*(vertical ? h/w : w/h))),1,1536);
    int padded=std::max(128,(width+31)/32*32);
    Floats input(padded*48*3,0);
    for (int y=0;y<48;++y) for(int x=0;x<width;++x) {
      double tx=(x+.5)/width, ty=(y+.5)/48;
      double u=b.left+b.width()*(vertical ? 1-ty : tx);
      double v=b.top+b.height()*(vertical ? tx : ty);
      im.sample(b.x(u,v),b.y(u,v),input,y*padded+x);
    }
    auto out=rec.run(input,padded,48);
    auto shape=out.GetTensorTypeAndShapeInfo().GetShape();
    check(shape.size()==3 && shape[0]==1 && shape[1]>0 && shape[1]<=800 &&
          shape[2]==static_cast<int64_t>(dict.size()));
    const float* p=out.GetTensorData<float>();
    double confidence=0;
    size_t previous=0, count=0;
    std::string text;
    for (int step=0;step<shape[1];++step,p+=dict.size()) {
      size_t index=std::max_element(p,p+dict.size())-p;
      if(index && index!=previous) {
        text+=dict[index]; confidence+=p[index]; ++count;
      }
      previous=index;
    }
    if (!count || text.find_first_not_of(" \t\r\n")==std::string::npos ||
        (confidence/=count)<.55 || !std::isfinite(confidence)) continue;
    double l=1,t=1,r=0,d=0;
    for (double u:{b.left,b.right}) for (double v:{b.top,b.bottom}) {
      double x=std::clamp(b.x(u,v)/im.w,0.,1.);
      double y=std::clamp(b.y(u,v)/im.h,0.,1.);
      l=std::min(l,x); r=std::max(r,x); t=std::min(t,y); d=std::max(d,y);
    }
    if(l>=r || t>=d) continue;
    if(!first) rows<<',';
    first=false;
    rows<<"{\"text\":"<<quote(text)<<",\"confidence\":"<<std::min(1.,confidence)
        <<",\"bbox\":["<<t<<','<<l<<','<<d<<','<<r<<"]}";
  }
  return rows.str()+"]";
}
} // namespace

int main(int argc, char** argv) {
#ifdef _WIN32
  _setmode(_fileno(stdin),_O_BINARY);
  _setmode(_fileno(stdout),_O_BINARY);
#endif
  try {
    check(argc==2);
    int threads=std::stoi(argv[1]);
    check(threads>=1 && threads<=8);
    Ort::Env env(ORT_LOGGING_LEVEL_ERROR,"Babel");
    env.DisableTelemetryEvents();
    Ort::SessionOptions opts;
    opts.SetIntraOpNumThreads(threads);
    opts.SetInterOpNumThreads(1);
    Network det(env,opts,readBytes(9929594));
    Network rec(env,opts,readBytes(21234383));
    auto dict=dictionary(rec);
    for (int i=0;i<24;++i) {
      uint32_t dims[2];
      if(!std::cin.read(reinterpret_cast<char*>(dims),sizeof dims))
        return std::cin.gcount()==0 ? 0 : 1;
      int w=static_cast<int>(dims[0]), h=static_cast<int>(dims[1]);
      check(w>0 && h>0 && w<=1536 && h<=1536);
      Image image{w,h,readBytes(size_t(w)*h*4)};
      std::cout<<page(image,det,rec,dict)<<std::endl;
    }
    return 0;
  } catch (const std::length_error&) {
    std::cout<<"{\"error\":\"dense\"}"<<std::endl;
  } catch (...) {
    std::cout<<"{\"error\":\"engine\"}"<<std::endl;
  }
  return 1;
}
