import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../../web/frame_api.dart';
import '../../data/book_session.dart';

/// 三帧编排（Stage 3）：维护 `prev / curr / next` 三个槽位对应哪一章，
/// 并把「点一下翻一章」翻译成轮播切换而不是重新加载。
///
/// 职责边界：
/// - 只决定"哪一章进哪个槽"和"切完要补什么"，不碰 DOM、不碰手势；
/// - 真正的 DOM 操作在父页 JS（`loadCarousel / cycleFrames / loadSlot / goSlotToPage`）；
/// - 页数、当前页的上报仍由 JS 主动回传，本类不重复计算。
///
/// 切槽后的校正（手册 §4.2）：新的 prev 是原 curr，停在首页，必须拉回**末页**；
/// 新的 next 是被顶掉的那个槽，内容已经过时，必须**补载**下一章。
/// 这两步漏掉就是"翻回去看到开头"和"往前翻到空槽"。
class ReaderFrameOrchestrator {
  ReaderFrameOrchestrator({required this.session, required this.api, int startIndex = 0})
    : _currIndex = startIndex;

  final BookSession session;
  final FrameApi api;

  int _currIndex;
  /// 前后章是否已预热完成。未完成时不允许轮播（否则会切到空槽），
  /// 由调用方退回整章重载——宁可慢一次，也不给空屏。
  bool _preloaded = false;
  int? _prevIndex;
  int? _nextIndex;

  int get currIndex => _currIndex;
  int? get prevIndex => _prevIndex;
  int? get nextIndex => _nextIndex;

  /// 相邻的可读章（跳过 `linear=false` 的封面/版权页等）。
  int? _adjacent(int from, int step) {
    var i = from + step;
    while (i >= 0 && i < session.spine.length) {
      if (session.spine[i].linear) return i;
      i += step;
    }
    return null;
  }

  String? _urlOf(int? index) {
    if (index == null) return null;
    return session.getSpineItemUrl(index);
  }

  /// 首屏优先装载：**只加载当前章**，前后章留到首屏之后异步预热。
  ///
  /// 三章一起加载时，首屏要等最大的那章排版完（实测 166 页/31k 字 ≈ +200ms）；
  /// 拆开后首屏只承担当前章，热身失败也不影响阅读。
  Future<void> loadFirst(int index) async {
    _currIndex = index;
    _prevIndex = _adjacent(index, -1);
    _nextIndex = _adjacent(index, 1);
    _preloaded = false;
    final url = _urlOf(index);
    if (url != null) await api.loadFrame(url);
    debugPrint('[orchestrator] 首章装载 curr=$index（prev/next 待预热）');
  }

  /// 首屏之后异步预热前后章；失败只是不能轮播，不影响已显示内容。
  Future<void> preloadAdjacent() async {
    final jobs = <Future<void>>[];
    final prevUrl = _urlOf(_prevIndex);
    final nextUrl = _urlOf(_nextIndex);
    if (prevUrl != null) {
      jobs.add(
        api.loadSlot('prev', prevUrl).then((_) => api.goSlotToPage('prev', -1)),
      );
    }
    if (nextUrl != null) jobs.add(api.loadSlot('next', nextUrl));
    try {
      await Future.wait(jobs);
      _preloaded = true;
      debugPrint('[orchestrator] 前后章预热完成 prev=$_prevIndex next=$_nextIndex');
    } catch (e) {
      _preloaded = false;
      debugPrint('[orchestrator] 前后章预热失败（下次翻章会整章重载）：$e');
    }
  }

  /// 目标章节是否正好是相邻槽位；是则返回切换方向，否则 null（需要整章重载）。
  ///
  /// 只有"前后各一章"才走轮播：目录跳远、带锚点/目标页的跳转都必须重载，
  /// 否则会切到错误的槽。
  int? stepDirectionFor(int targetIndex) {
    if (targetIndex == _nextIndex) return 1;
    if (targetIndex == _prevIndex) return -1;
    return null;
  }

  /// 执行一次轮播。
  ///
  /// 顺序参考 lumina：**先定位、后轮转**——
  /// 前进时把 `next` 拨到首页、后退时把 `prev` 拨到末页，再改 id。
  /// 这样轮转的瞬间目标帧已经是正确页，不需要"转完再校正"，
  /// 少一次跨进程往返，也不会出现"翻回去先看到开头再跳末页"。
  ///
  /// 空槽补载放在最后且不 await：翻页响应不被补载拖慢，补载失败
  /// 下次切换会退回整章重载。
  Future<int?> step(int direction) async {
    final target = direction > 0 ? _nextIndex : _prevIndex;
    if (target == null) return null;
    // 预热没完成时切过去会是空槽：让调用方走整章重载。
    if (!_preloaded) return null;

    // ① 预定位目标帧
    try {
      if (direction > 0) {
        await api.goSlotToPage('next', 0);
      } else {
        await api.goSlotToPage('prev', -1);
      }
    } catch (e) {
      debugPrint('[orchestrator] 目标帧预定位失败（继续轮转）：$e');
    }

    // ② 轮转（只改 id 与层级）
    try {
      await api.cycleFrames(direction);
    } catch (e) {
      debugPrint('[orchestrator] 轮播失败（dir=$direction）：$e');
      return null;
    }

    // ③ 重算三槽索引
    if (direction > 0) {
      _prevIndex = _currIndex;
      _currIndex = target;
      _nextIndex = _adjacent(_currIndex, 1);
    } else {
      _nextIndex = _currIndex;
      _currIndex = target;
      _prevIndex = _adjacent(_currIndex, -1);
    }

    // ④ 补载被顶掉的那一侧（不阻塞）
    if (direction > 0) {
      final nextUrl = _urlOf(_nextIndex);
      if (nextUrl != null) {
        unawaited(
          api.loadSlot('next', nextUrl).catchError((Object e) {
            debugPrint('[orchestrator] next 补载失败（下次切换会重载）：$e');
          }),
        );
      }
    } else {
      final prevUrl = _urlOf(_prevIndex);
      if (prevUrl != null) {
        unawaited(
          api.loadSlot('prev', prevUrl).catchError((Object e) {
            debugPrint('[orchestrator] prev 补载失败（下次切换会重载）：$e');
          }),
        );
      }
    }

    debugPrint(
      '[orchestrator] 轮播完成 curr=$_currIndex prev=$_prevIndex next=$_nextIndex',
    );
    return _currIndex;
  }


}
