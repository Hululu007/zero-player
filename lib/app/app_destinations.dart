import 'package:flutter/material.dart';

enum AppNavigationOrigin { root }

/// Lightweight entry metadata; visiting Discover does not construct the pages.
const appDestinations = [
  ('/discover', '发现', Icons.explore_outlined, '选择这次想做的事'),
  ('/', '影院', Icons.movie_outlined, '影片、剧集与推荐'),
  ('/live', '直播', Icons.live_tv, '直播频道与节目'),
  ('/radio', '广播', Icons.radio_outlined, '电台与广播节目'),
  ('/music', '音乐', Icons.library_music_outlined, '歌曲、歌单与本地音乐'),
  ('/publications', '出版图书', Icons.menu_book_outlined, '本地图书与出版读物'),
  ('/reading', '网络小说', Icons.auto_stories_outlined, '发现小说、书架与继续阅读'),
  ('/comics', '网络漫画', Icons.collections_bookmark_outlined, '漫画发现与书架'),
  ('/audiobooks', '网络听书', Icons.headphones_outlined, '有声书与听书进度'),
  ('/cloud-resources', '网盘资源', Icons.cloud_download_outlined, '分享链接与下载'),
  ('/local', '本地视频', Icons.video_file_outlined, '打开本机视频文件'),
];

bool destinationAvailable(String path, {required bool television}) =>
    appDestinations.any((entry) => entry.$1 == path) &&
    !(television && path == '/publications');

String resolveAppHome(String path, {required bool television}) =>
    destinationAvailable(path, television: television) ? path : '/discover';
