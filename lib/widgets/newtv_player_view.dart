import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

/// Web-based NewTV playback surface.
///
/// Flutter owns playback controls. Android/iOS/macOS use webview_flutter;
/// Windows uses the texture-backed WebView2 implementation so Flutter
/// controls can be painted above the video surface.
class NewTvPlayerController extends ChangeNotifier {
  Future<void> Function(String script)? _executeScript;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  bool isPlaying = false;
  bool isReady = false;
  String? error;

  void _attach(Future<void> Function(String script) executeScript) {
    _executeScript = executeScript;
  }

  void _detach() {
    _executeScript = null;
  }

  Future<void> _command(String name, [Map<String, Object?> args = const {}]) async {
    final execute = _executeScript;
    if (execute == null) return;
    final payload = jsonEncode(args);
    await execute('window.selenePlayer && window.selenePlayer.$name($payload);');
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
      // Ignore malformed page messages.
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
    this.live = false,
  });

  final String url;
  final Map<String, String> headers;
  final Duration startAt;
  final NewTvPlayerController controller;
  final VoidCallback? onReady;
  final ValueChanged<Object>? onError;
  final bool live;

  @override
  State<NewTvPlayerView> createState() => _NewTvPlayerViewState();
}

class _NewTvPlayerViewState extends State<NewTvPlayerView> {
  WebViewController? _web;
  WebviewController? _windowsWeb;
  bool _windowsInitialized = false;
  bool _readyNotified = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) {
      _initializeWindowsWebView();
    } else {
      _initializeStandardWebView();
    }
  }

  void _initializeStandardWebView() {
    final web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'SeleneBridge',
        onMessageReceived: (message) => _handleBridgeMessage(message.message),
      )
      ..setNavigationDelegate(NavigationDelegate(
        onWebResourceError: (error) {
          widget.onError?.call(StateError(error.description));
        },
      ));
    _web = web;
    widget.controller._attach(web.runJavaScript);
    _loadHtml(web);
  }

  Future<void> _initializeWindowsWebView() async {
    final web = WebviewController();
    _windowsWeb = web;
    web.webMessage.listen((message) {
      final raw = message is String ? message : jsonEncode(message);
      _handleBridgeMessage(raw);
    });
    web.onLoadError.listen((error) {
      widget.onError?.call(StateError('WebView2 页面加载失败：$error'));
    });

    try {
      await web.initialize();
      if (!mounted) {
        await web.dispose();
        return;
      }
      _windowsInitialized = true;
      widget.controller._attach((script) async { await web.executeScript(script); });
      await _loadWindowsHtml(web);
      if (mounted) setState(() {});
    } catch (error) {
      widget.onError?.call(StateError(
        'Windows WebView2 初始化失败，请安装 Microsoft Edge WebView2 Runtime：$error',
      ));
    }
  }

  void _handleBridgeMessage(String raw) {
    widget.controller._handleMessage(raw);
    if (widget.controller.isReady && !_readyNotified) {
      _readyNotified = true;
      widget.onReady?.call();
    }
    if (widget.controller.error case final error?) {
      widget.onError?.call(StateError(error));
    }
  }

  String _buildHtml() {
    final headers = jsonEncode(widget.headers);
    final url = jsonEncode(widget.url);
    final start = widget.startAt.inMilliseconds / 1000;
    final uri = Uri.tryParse(widget.url);
    final query = uri?.queryParameters ?? const <String, String>{};
    final sourceType = ((uri?.path.toLowerCase().endsWith('.m3u8') ?? false) ||
            query['format']?.toLowerCase() == 'm3u8' ||
            query['type']?.toLowerCase() == 'm3u8')
        ? 'm3u8'
        : '';
    final sourceTypeJson = jsonEncode(sourceType);
    return '''
<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
<style>html,body,#player{margin:0;width:100%;height:100%;background:#000;overflow:hidden}.art-video-player .art-controls{display:none!important}.art-video-player .art-mask{display:none!important}</style>
</head><body><div id="player"></div><script>
const source=$url, requestHeaders=$headers, initialPosition=$start, isLive=${widget.live};
const sourceType=$sourceTypeJson;
let hls=null, art=null, video=null, failureStage='bootstrap';
function send(type, extra={}) {
 const payload=JSON.stringify({type,...extra});
 if(window.chrome && window.chrome.webview) window.chrome.webview.postMessage(payload);
 else if(window.SeleneBridge) SeleneBridge.postMessage(payload);
}
function fail(error,stage=failureStage) {
 const message=String(error && error.message || error);
 const detail=stage+': '+message+' | type='+(sourceType||'auto')+' | live='+isLive+' | HlsSupported='+(typeof Hls!=='undefined' && Hls.isSupported());
 send('error',{message:detail});
}
window.addEventListener('error',event=>fail(event.message||'JavaScript error','javascript'));
window.addEventListener('unhandledrejection',event=>fail(event.reason||'Unhandled promise rejection','promise'));
window.selenePlayer={
 play:()=>video&&video.play().catch(fail),
 pause:()=>video&&video.pause(),
 seek:({seconds})=>{if(video)video.currentTime=seconds||0},
 setRate:({rate})=>{if(video)video.playbackRate=rate||1},
 setVolume:({volume})=>{if(video)video.volume=Math.max(0,Math.min(1,volume||0))}
};
function loadScript(urls){
 return new Promise((resolve,reject)=>{
  const attempt=(index)=>{
   if(index>=urls.length){reject(new Error('无法加载脚本：'+urls.join(' / ')));return}
   const script=document.createElement('script');script.src=urls[index];script.onload=resolve;
   script.onerror=()=>{script.remove();attempt(index+1)};document.head.appendChild(script);
  };attempt(0);
 });
}
function loadStyle(urls){
 return new Promise((resolve,reject)=>{
  const attempt=(index)=>{
   if(index>=urls.length){reject(new Error('无法加载播放器样式：'+urls.join(' / ')));return}
   const link=document.createElement('link');link.rel='stylesheet';link.href=urls[index];link.onload=resolve;
   link.onerror=()=>{link.remove();attempt(index+1)};document.head.appendChild(link);
  };attempt(0);
 });
}
function init(){
 try{
  failureStage='artplayer-init';
  if(typeof Artplayer==='undefined')throw new Error('ArtPlayer 脚本未加载');
  if(sourceType==='m3u8' && typeof Hls==='undefined')throw new Error('HLS.js 脚本未加载');
  art=new Artplayer({container:'#player',url:source,type:sourceType,isLive:isLive,autoplay:true,muted:false,playsInline:true,setting:false,hotkey:false,fullscreen:false,fullscreenWeb:false,contextmenu:false,customType:{
   m3u8:(video,url)=>{failureStage='hls-init';if(Hls.isSupported()){hls=new Hls({enableWorker:true,lowLatencyMode:false,xhrSetup:(xhr)=>{for(const [key,value] of Object.entries(requestHeaders||{}))xhr.setRequestHeader(key,value)}});hls.loadSource(url);hls.attachMedia(video);let recoveries=0;hls.on(Hls.Events.ERROR,(_,data)=>{if(data.fatal){if(recoveries++>=3){fail('fatal '+data.type+'/'+data.details,'hls-fatal');return}if(data.type===Hls.ErrorTypes.NETWORK_ERROR)hls.startLoad();else if(data.type===Hls.ErrorTypes.MEDIA_ERROR)hls.recoverMediaError();else fail('fatal '+data.type+'/'+data.details,'hls-fatal')}})}else if(video.canPlayType('application/vnd.apple.mpegurl'))video.src=url;else fail('浏览器不支持 HLS','hls-support')}
  }});
  failureStage='media-load';
  video=art.video;
  const notifyReady=()=>send('ready');
  art.on('ready',notifyReady);
  art.on('video:canplay',notifyReady);
  video.addEventListener('loadedmetadata',()=>{if(initialPosition>0)video.currentTime=initialPosition;notifyReady()});
  video.addEventListener('canplay',notifyReady);
  video.addEventListener('playing',notifyReady);
  video.addEventListener('error',()=>fail('code='+(video.error?.code||'unknown')+' '+(video.error?.message||'视频加载失败'),'media-element'));
  setInterval(()=>send('state',{position:video.currentTime*1000||0,duration:video.duration*1000||0,playing:!video.paused}),500);
 }catch(e){fail(e)}
}
failureStage='cdn-load';
// CSS 只负责外观：CDN 样式不可用时仍继续初始化播放器，不能因此回退到 MediaKit。
loadStyle(['https://cdn.jsdelivr.net/npm/artplayer/dist/artplayer.css','https://unpkg.com/artplayer/dist/artplayer.css'])
 .catch(error=>console.warn('ArtPlayer CSS unavailable; continue without stylesheet',error));
Promise.all([
 loadScript(['https://cdn.jsdelivr.net/npm/artplayer/dist/artplayer.js','https://unpkg.com/artplayer/dist/artplayer.js']),
 sourceType==='m3u8'
  ? loadScript(['https://cdn.jsdelivr.net/npm/hls.js@1/dist/hls.min.js','https://unpkg.com/hls.js@1/dist/hls.min.js'])
  : Promise.resolve()
]).then(()=>{if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',init);else init()})
.catch(error=>fail(error,'cdn-script-load'));
</script></body></html>''';
  }

  Future<void> _loadHtml(WebViewController web) async {
    await web.loadHtmlString(_buildHtml());
  }

  Future<void> _loadWindowsHtml(WebviewController web) async {
    await web.loadStringContent(_buildHtml());
  }

  @override
  void didUpdateWidget(covariant NewTvPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (_web != null) widget.controller._attach(_web!.runJavaScript);
      if (_windowsWeb != null) {
        final windowsWeb = _windowsWeb!;
        widget.controller._attach((script) async { await windowsWeb.executeScript(script); });
      }
    }
    if (oldWidget.url != widget.url) {
      _readyNotified = false;
      widget.controller.isReady = false;
      widget.controller.error = null;
      if (_web != null) {
        _loadHtml(_web!);
      } else if (_windowsWeb != null && _windowsInitialized) {
        _loadWindowsHtml(_windowsWeb!);
      }
    }
  }

  @override
  void dispose() {
    widget.controller._detach();
    _windowsWeb?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Platform.isWindows) {
      if (!_windowsInitialized || _windowsWeb == null) {
        return const ColoredBox(
          color: Colors.black,
          child: Center(child: CircularProgressIndicator()),
        );
      }
      return Webview(_windowsWeb!);
    }
    return _web == null
        ? const ColoredBox(color: Colors.black)
        : WebViewWidget(controller: _web!);
  }
}
