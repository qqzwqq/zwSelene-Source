import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Web-based NewTV playback surface.
///
/// The Flutter layer owns controls and sends commands through [controller].
/// The embedded page only hosts ArtPlayer + HLS.js and reports playback state.
class NewTvPlayerController extends ChangeNotifier {
  WebViewController? _web;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  bool isPlaying = false;
  bool isReady = false;
  String? error;

  void _attach(WebViewController controller) => _web = controller;

  Future<void> _command(String name, [Map<String, Object?> args = const {}]) async {
    final web = _web;
    if (web == null) return;
    final payload = jsonEncode(args);
    await web.runJavaScript('window.selenePlayer && window.selenePlayer.$name($payload);');
  }

  Future<void> play() => _command('play');
  Future<void> pause() => _command('pause');
  Future<void> seek(Duration value) => _command('seek', {'seconds': value.inMilliseconds / 1000});
  Future<void> setRate(double value) => _command('setRate', {'rate': value});
  Future<void> setVolume(double value) => _command('setVolume', {'volume': value});

  void _handleMessage(String raw) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      switch (data['type']) {
        case 'ready':
          isReady = true;
          break;
        case 'state':
          position = Duration(milliseconds: ((data['position'] as num?) ?? 0).round());
          duration = Duration(milliseconds: ((data['duration'] as num?) ?? 0).round());
          isPlaying = data['playing'] == true;
          break;
        case 'error':
          error = data['message']?.toString() ?? 'NewTV 播放器发生错误';
          break;
      }
      notifyListeners();
    } catch (_) {
      // Ignore malformed page messages; the WebView may emit console payloads.
    }
  }
}

class NewTvPlayerView extends StatefulWidget {
  const NewTvPlayerView({
    super.key,
    required this.url,
    required this.controller,
    this.headers = const {},
    this.startAt = Duration.zero,
    this.onReady,
    this.onError,
  });

  final String url;
  final Map<String, String> headers;
  final Duration startAt;
  final NewTvPlayerController controller;
  final VoidCallback? onReady;
  final ValueChanged<Object>? onError;

  @override
  State<NewTvPlayerView> createState() => _NewTvPlayerViewState();
}

class _NewTvPlayerViewState extends State<NewTvPlayerView> {
  late final WebViewController _web;
  bool _readyNotified = false;

  @override
  void initState() {
    super.initState();
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'SeleneBridge',
        onMessageReceived: (message) {
          widget.controller._handleMessage(message.message);
          if (widget.controller.isReady && !_readyNotified) {
            _readyNotified = true;
            widget.onReady?.call();
          }
          if (widget.controller.error case final error?) widget.onError?.call(StateError(error));
        },
      )
      ..setNavigationDelegate(NavigationDelegate(
        onWebResourceError: (error) {
          widget.onError?.call(StateError(error.description));
        },
      ));
    widget.controller._attach(_web);
    _loadPlayer();
  }

  Future<void> _loadPlayer() async {
    final headers = jsonEncode(widget.headers);
    final url = jsonEncode(widget.url);
    final start = widget.startAt.inMilliseconds / 1000;
    final html = '''
<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
<link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/artplayer/dist/artplayer.css">
<style>html,body,#player{margin:0;width:100%;height:100%;background:#000;overflow:hidden}.art-video-player .art-controls{display:none!important}.art-video-player .art-mask{display:none!important}</style>
<script src="https://cdn.jsdelivr.net/npm/artplayer/dist/artplayer.js"></script>
<script src="https://cdn.jsdelivr.net/npm/hls.js@1/dist/hls.min.js"></script>
</head><body><div id="player"></div><script>
const source=$url, requestHeaders=$headers, initialPosition=$start;
let hls=null, art=null, video=null;
function send(type, extra={}) { SeleneBridge.postMessage(JSON.stringify({type,...extra})); }
function fail(error) { send('error',{message:String(error && error.message || error)}); }
window.selenePlayer={
 play:()=>video&&video.play().catch(fail),
 pause:()=>video&&video.pause(),
 seek:({seconds})=>{if(video)video.currentTime=seconds||0},
 setRate:({rate})=>{if(video)video.playbackRate=rate||1},
 setVolume:({volume})=>{if(video)video.volume=Math.max(0,Math.min(1,volume||0))}
};
function init(){
 try{
  art=new Artplayer({container:'#player',url:source,autoplay:true,muted:false,playsInline:true,setting:false,hotkey:false,fullscreen:false,fullscreenWeb:false,contextmenu:false,customType:{
   m3u8:(video,url)=>{if(Hls.isSupported()){hls=new Hls({enableWorker:true,lowLatencyMode:false,xhrSetup:(xhr)=>{for(const [key,value] of Object.entries(requestHeaders||{}))xhr.setRequestHeader(key,value)}});hls.loadSource(url);hls.attachMedia(video);let recoveries=0;hls.on(Hls.Events.ERROR,(_,data)=>{if(data.fatal){if(recoveries++>=3){fail(data.details);return}if(data.type===Hls.ErrorTypes.NETWORK_ERROR)hls.startLoad();else if(data.type===Hls.ErrorTypes.MEDIA_ERROR)hls.recoverMediaError();else fail(data.details)}})}else if(video.canPlayType('application/vnd.apple.mpegurl'))video.src=url;else fail('浏览器不支持 HLS')}
  }});
  video=art.video;
  video.addEventListener('loadedmetadata',()=>{if(initialPosition>0)video.currentTime=initialPosition;send('ready')});
  video.addEventListener('error',()=>fail(video.error?.message||'视频加载失败'));
  setInterval(()=>send('state',{position:video.currentTime*1000||0,duration:video.duration*1000||0,playing:!video.paused}),500);
 }catch(e){fail(e)}
}
if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',init);else init();
</script></body></html>''';
    await _web.loadHtmlString(html);
  }

  @override
  void didUpdateWidget(covariant NewTvPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      widget.controller._attach(_web);
    }
    if (oldWidget.url != widget.url) _loadPlayer();
  }

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _web);
}
