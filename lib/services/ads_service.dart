import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../core/theme/app_theme.dart';

class AdsService {
  static final AdsService instance = AdsService._internal();
  AdsService._internal();

  static const MethodChannel _attChannel = MethodChannel('com.fileease/att');
  static const int _attStatusAuthorized = 3;

  /// Master switch for AdMob ads across the entire app.
  /// Set to true for production release.
  static const bool adsEnabled = true;

  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  /// Notifies ad widgets once ATT (on iOS) and MobileAds initialization finish.
  final ValueNotifier<bool> initializedNotifier = ValueNotifier<bool>(false);

  Future<void>? _initializeFuture;
  int? _attStatus;

  /// Returns true when tracking is authorized (or on non-iOS platforms).
  bool get isTrackingAuthorized {
    if (kIsWeb || !Platform.isIOS) return true;
    return _attStatus == _attStatusAuthorized;
  }

  AdRequest _buildAdRequest() {
    if (!kIsWeb && Platform.isIOS) {
      return AdRequest(nonPersonalizedAds: !isTrackingAuthorized);
    }
    return const AdRequest();
  }

  // Track operations and cooldowns for full-screen ads
  int _successfulOperationsCount = 0;
  DateTime? _lastInterstitialShownAt;
  bool _isShowingFullScreenAd = false;

  // App Open Ad state and lifecycle guards
  AppOpenAd? _appOpenAd;
  bool _isAppOpenLoading = false;
  DateTime? _appOpenLoadedAt;
  DateTime? _lastAppOpenShownAt;
  DateTime? _backgroundedAt;
  int _externalActivityDepth = 0;
  DateTime? _suppressAppOpenUntil;
  static const Duration _appOpenMaxCacheDuration = Duration(hours: 4);
  static const Duration _appOpenCooldown = Duration(seconds: 90);
  static const Duration _minBackgroundDurationForAppOpen = Duration(seconds: 5);

  // Interstitial Ad instance
  InterstitialAd? _interstitialAd;
  bool _isInterstitialLoading = false;

  // Official Google AdMob Production & Test Ad Unit IDs
  static String get bannerAdUnitId {
    if (kIsWeb) return '';
    if (Platform.isAndroid) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/6300978111' // Android Banner Test
          : 'ca-app-pub-9046523366518719/4252910008'; // Android Banner Production
    } else if (Platform.isIOS) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/2934735716' // iOS Banner Test
          : 'ca-app-pub-9046523366518719/6246316827'; // iOS Banner Production
    }
    return '';
  }

  static String get interstitialAdUnitId {
    if (kIsWeb) return '';
    if (Platform.isAndroid) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/1033173712' // Android Interstitial Test
          : 'ca-app-pub-9046523366518719/2888304559'; // Android Interstitial Production
    } else if (Platform.isIOS) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/4411468910' // iOS Interstitial Test
          : 'ca-app-pub-9046523366518719/6775753687'; // iOS Interstitial Production
    }
    return '';
  }

  static String get rewardedAdUnitId {
    if (kIsWeb) return '';
    if (Platform.isAndroid) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/5224354917' // Android Rewarded Test
          : 'ca-app-pub-9046523366518719/6687501651'; // Android Rewarded Production
    } else if (Platform.isIOS) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/1712485313' // iOS Rewarded Test
          : 'ca-app-pub-9046523366518719/5131499529'; // iOS Rewarded Production
    }
    return '';
  }

  static String get appOpenAdUnitId {
    if (kIsWeb) return '';
    if (Platform.isAndroid) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/9257395921' // Android App Open Test
          : 'ca-app-pub-9046523366518719/6558042476'; // Android App Open Production
    } else if (Platform.isIOS) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/5575463023' // iOS App Open Test
          : 'ca-app-pub-9046523366518719/5324851852'; // iOS App Open Production
    }
    return '';
  }

  static String get nativeAdUnitId {
    if (kIsWeb) return '';
    if (Platform.isAndroid) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/2247696110' // Android Native Test
          : 'ca-app-pub-9046523366518719/4586485255'; // Android Native Production
    } else if (Platform.isIOS) {
      return kDebugMode
          ? 'ca-app-pub-3940256099942544/3986624511' // iOS Native Test
          : 'ca-app-pub-9046523366518719/2562957146'; // iOS Native Production
    }
    return '';
  }

  // Rewarded Ad instance
  RewardedAd? _rewardedAd;
  bool _isRewardedLoading = false;

  /// Initialize App Tracking Transparency (iOS) and Mobile Ads SDK safely
  Future<void> initialize() {
    if (!adsEnabled || _isInitialized) return Future.value();
    return _initializeFuture ??= _initializeInternal();
  }

  Future<void> _initializeInternal() async {
    if (!adsEnabled) return;
    if (_isInitialized) return;
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      // Desktop & Web fallback - Ads disabled gracefully
      _isInitialized = true;
      initializedNotifier.value = true;
      return;
    }

    if (Platform.isIOS) {
      await _requestTrackingAuthorization();
    }

    try {
      await MobileAds.instance.initialize();
      _isInitialized = true;
      initializedNotifier.value = true;
      _preloadAppOpen();
      _preloadInterstitial();
      _preloadRewarded();
    } catch (_) {
      // Never crash app if ads fail to initialize (offline, adblock, network error)
      _isInitialized = false;
      _initializeFuture = null;
    }
  }

  Future<void> _requestTrackingAuthorization() async {
    try {
      final status = await _attChannel.invokeMethod<int>(
        'requestTrackingAuthorization',
      );
      _attStatus = status ?? 2;
    } catch (_) {
      // Fall back to non-personalized ads if ATT channel is unavailable
      _attStatus = 2;
    }
  }

  /// Preload rewarded ad in background
  void _preloadRewarded() {
    if (!_isInitialized ||
        !isSupportedPlatform ||
        _isRewardedLoading ||
        _rewardedAd != null) {
      return;
    }

    _isRewardedLoading = true;
    RewardedAd.load(
      adUnitId: rewardedAdUnitId,
      request: _buildAdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _rewardedAd = ad;
          _isRewardedLoading = false;
        },
        onAdFailedToLoad: (error) {
          _isRewardedLoading = false;
          _rewardedAd = null;
        },
      ),
    );
  }

  /// Show Rewarded Ad to unlock premium/batch feature
  void showRewardedAd({
    required VoidCallback onUserEarnedReward,
    VoidCallback? onAdDismissed,
  }) {
    if (!adsEnabled) {
      // If ads are hidden/disabled, grant access immediately
      onUserEarnedReward();
      return;
    }

    if (_rewardedAd != null && !_isShowingFullScreenAd) {
      _rewardedAd!.fullScreenContentCallback = FullScreenContentCallback(
        onAdShowedFullScreenContent: (ad) {
          _isShowingFullScreenAd = true;
        },
        onAdDismissedFullScreenContent: (ad) {
          _isShowingFullScreenAd = false;
          ad.dispose();
          _rewardedAd = null;
          _preloadRewarded();
          onAdDismissed?.call();
        },
        onAdFailedToShowFullScreenContent: (ad, error) {
          _isShowingFullScreenAd = false;
          ad.dispose();
          _rewardedAd = null;
          _preloadRewarded();
          // Never block user if ad fails to show
          onUserEarnedReward();
        },
      );
      _isShowingFullScreenAd = true;
      _rewardedAd!.show(
        onUserEarnedReward: (AdWithoutView ad, RewardItem reward) {
          onUserEarnedReward();
        },
      );
    } else {
      // Not preloaded yet; preload and grant reward
      _preloadRewarded();
      onUserEarnedReward();
    }
  }

  /// Mark start of an external OS picker/share/viewer flow so App Open does not trigger on return
  void beginExternalActivity() {
    _externalActivityDepth++;
  }

  /// Mark end of an external OS picker/share/viewer flow with a short grace window
  void endExternalActivity() {
    if (_externalActivityDepth > 0) {
      _externalActivityDepth--;
    }
    _suppressAppOpenUntil = DateTime.now().add(const Duration(seconds: 2));
  }

  /// Track app foreground/background transitions for App Open Ads
  void onAppStateChanged(AppLifecycleState state) {
    if (!adsEnabled || !isSupportedPlatform) return;

    if (state == AppLifecycleState.paused) {
      if (_externalActivityDepth == 0 && !_isShowingFullScreenAd) {
        _backgroundedAt = DateTime.now();
      }
      return;
    }

    if (state == AppLifecycleState.resumed) {
      final now = DateTime.now();
      final backgroundedAt = _backgroundedAt;
      _backgroundedAt = null;

      if (_externalActivityDepth > 0) return;
      if (_suppressAppOpenUntil != null && now.isBefore(_suppressAppOpenUntil!)) {
        return;
      }
      if (backgroundedAt == null ||
          now.difference(backgroundedAt) < _minBackgroundDurationForAppOpen) {
        return;
      }

      showAppOpenIfAvailable();
    }
  }

  bool get _isAppOpenAdAvailable {
    if (_appOpenAd == null || _appOpenLoadedAt == null) return false;
    return DateTime.now().difference(_appOpenLoadedAt!) <
        _appOpenMaxCacheDuration;
  }

  /// Preload App Open Ad in background
  void _preloadAppOpen() {
    if (!_isInitialized ||
        !isSupportedPlatform ||
        _isAppOpenLoading ||
        _isAppOpenAdAvailable) {
      return;
    }

    if (_appOpenAd != null) {
      _appOpenAd!.dispose();
      _appOpenAd = null;
    }

    _isAppOpenLoading = true;
    AppOpenAd.load(
      adUnitId: appOpenAdUnitId,
      request: _buildAdRequest(),
      adLoadCallback: AppOpenAdLoadCallback(
        onAdLoaded: (ad) {
          _appOpenAd = ad;
          _appOpenLoadedAt = DateTime.now();
          _isAppOpenLoading = false;
        },
        onAdFailedToLoad: (error) {
          _isAppOpenLoading = false;
          _appOpenAd = null;
          _appOpenLoadedAt = null;
        },
      ),
    );
  }

  /// Show cached App Open Ad when eligible and past cooldown
  void showAppOpenIfAvailable() {
    if (!adsEnabled || !_isInitialized || !isSupportedPlatform) return;
    if (_isShowingFullScreenAd) return;

    final now = DateTime.now();
    if (_lastAppOpenShownAt != null &&
        now.difference(_lastAppOpenShownAt!) < _appOpenCooldown) {
      return;
    }

    if (!_isAppOpenAdAvailable) {
      _preloadAppOpen();
      return;
    }

    final ad = _appOpenAd!;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdShowedFullScreenContent: (ad) {
        _isShowingFullScreenAd = true;
      },
      onAdDismissedFullScreenContent: (ad) {
        _isShowingFullScreenAd = false;
        ad.dispose();
        _appOpenAd = null;
        _appOpenLoadedAt = null;
        _preloadAppOpen();
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        _isShowingFullScreenAd = false;
        ad.dispose();
        _appOpenAd = null;
        _appOpenLoadedAt = null;
        _preloadAppOpen();
      },
    );

    _lastAppOpenShownAt = now;
    _isShowingFullScreenAd = true;
    ad.show();
  }

  /// Preload interstitial ad in the background
  void _preloadInterstitial() {
    if (!_isInitialized ||
        !isSupportedPlatform ||
        _isInterstitialLoading ||
        _interstitialAd != null) {
      return;
    }

    _isInterstitialLoading = true;
    InterstitialAd.load(
      adUnitId: interstitialAdUnitId,
      request: _buildAdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _interstitialAd = ad;
          _isInterstitialLoading = false;
          _interstitialAd!.fullScreenContentCallback =
              FullScreenContentCallback(
                onAdShowedFullScreenContent: (ad) {
                  _isShowingFullScreenAd = true;
                },
                onAdDismissedFullScreenContent: (ad) {
                  _isShowingFullScreenAd = false;
                  ad.dispose();
                  _interstitialAd = null;
                  _preloadInterstitial(); // Preload next one
                },
                onAdFailedToShowFullScreenContent: (ad, error) {
                  _isShowingFullScreenAd = false;
                  ad.dispose();
                  _interstitialAd = null;
                  _preloadInterstitial();
                },
              );
        },
        onAdFailedToLoad: (error) {
          _isInterstitialLoading = false;
          _interstitialAd = null;
        },
      ),
    );
  }

  /// Triggered after a successfully completed export/compression
  /// Shows ad only if frequency cap is met (every 2 successful operations & min 60s cooldown)
  void notifyOperationCompleted() {
    if (!adsEnabled || _isShowingFullScreenAd) return;
    _successfulOperationsCount++;

    final now = DateTime.now();
    final cooldownPassed =
        _lastInterstitialShownAt == null ||
        now.difference(_lastInterstitialShownAt!).inSeconds >= 60;

    if (_successfulOperationsCount % 2 == 0 && cooldownPassed) {
      if (_interstitialAd != null) {
        _lastInterstitialShownAt = now;
        _isShowingFullScreenAd = true;
        _interstitialAd!.show();
      } else {
        _preloadInterstitial();
      }
    }
  }

  bool get isSupportedPlatform {
    if (!adsEnabled) return false;
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isIOS;
  }
}

/// Responsive Anchored Adaptive Banner Ad Widget
class AdBannerWidget extends StatefulWidget {
  const AdBannerWidget({super.key});

  @override
  State<AdBannerWidget> createState() => _AdBannerWidgetState();
}

class _AdBannerWidgetState extends State<AdBannerWidget> {
  BannerAd? _bannerAd;
  bool _isLoaded = false;
  bool _isLoading = false;
  int? _loadedWidth;

  @override
  void initState() {
    super.initState();
    if (!AdsService.instance.isInitialized) {
      AdsService.instance.initializedNotifier.addListener(_onAdsInitialized);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AdsService.instance.isInitialized) {
      _loadBanner();
    }
  }

  void _onAdsInitialized() {
    if (!mounted || !AdsService.instance.isInitialized) return;
    AdsService.instance.initializedNotifier.removeListener(_onAdsInitialized);
    _loadBanner();
  }

  Future<void> _loadBanner() async {
    if (!mounted ||
        !AdsService.adsEnabled ||
        !AdsService.instance.isInitialized ||
        !AdsService.instance.isSupportedPlatform ||
        _isLoading ||
        _bannerAd != null) {
      return;
    }

    final width = MediaQuery.sizeOf(context).width.truncate();
    if (width <= 0 || _loadedWidth == width) return;

    _isLoading = true;
    _loadedWidth = width;

    AdSize adSize = AdSize.banner;
    try {
      final adaptiveSize = await AdSize.getLargeAnchoredAdaptiveBannerAdSize(
        width,
      );
      if (adaptiveSize != null) {
        adSize = adaptiveSize;
      }
    } catch (_) {
      adSize = AdSize.banner;
    }

    if (!mounted) {
      _isLoading = false;
      return;
    }

    final banner = BannerAd(
      adUnitId: AdsService.bannerAdUnitId,
      size: adSize,
      request: AdsService.instance._buildAdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (ad) {
          _isLoading = false;
          if (mounted) {
            setState(() {
              _isLoaded = true;
            });
          } else {
            ad.dispose();
          }
        },
        onAdFailedToLoad: (ad, error) {
          _isLoading = false;
          ad.dispose();
          _bannerAd = null;
          if (mounted) {
            setState(() {
              _isLoaded = false;
            });
          }
        },
      ),
    );

    _bannerAd = banner;
    await banner.load();
  }

  @override
  void dispose() {
    AdsService.instance.initializedNotifier.removeListener(_onAdsInitialized);
    _bannerAd?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AdsService.adsEnabled || !_isLoaded || _bannerAd == null) {
      // Invisible zero-height container so UI doesn't break if ad isn't available
      return const SizedBox.shrink();
    }

    return Container(
      width: _bannerAd!.size.width.toDouble(),
      height: _bannerAd!.size.height.toDouble(),
      alignment: Alignment.center,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: AdWidget(ad: _bannerAd!),
    );
  }
}

/// Theme-matched Native Advanced Ad Widget using official Google AdMob Native Templates
class AdNativeWidget extends StatefulWidget {
  final TemplateType templateType;

  const AdNativeWidget({super.key, this.templateType = TemplateType.small});

  @override
  State<AdNativeWidget> createState() => _AdNativeWidgetState();
}

class _AdNativeWidgetState extends State<AdNativeWidget> {
  NativeAd? _nativeAd;
  bool _isLoaded = false;
  bool? _loadedForDark;

  @override
  void initState() {
    super.initState();
    if (!AdsService.instance.isInitialized) {
      AdsService.instance.initializedNotifier.addListener(_onAdsInitialized);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AdsService.instance.isInitialized) {
      _loadNativeAd();
    }
  }

  void _onAdsInitialized() {
    if (!mounted || !AdsService.instance.isInitialized) return;
    AdsService.instance.initializedNotifier.removeListener(_onAdsInitialized);
    _loadNativeAd();
  }

  void _loadNativeAd() {
    if (!mounted ||
        !AdsService.adsEnabled ||
        !AdsService.instance.isInitialized ||
        !AdsService.instance.isSupportedPlatform ||
        _nativeAd != null) {
      return;
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    _loadedForDark = isDark;

    final bgColor = isDark ? AppColors.surfaceDark : AppColors.cardLight;
    final primaryText = isDark
        ? AppColors.textPrimaryDark
        : AppColors.textPrimaryLight;
    final secondaryText = isDark
        ? AppColors.textSecondaryDark
        : AppColors.textSecondaryLight;

    final ad = NativeAd(
      adUnitId: AdsService.nativeAdUnitId,
      request: AdsService.instance._buildAdRequest(),
      listener: NativeAdListener(
        onAdLoaded: (ad) {
          if (mounted) {
            setState(() {
              _isLoaded = true;
            });
          } else {
            ad.dispose();
          }
        },
        onAdFailedToLoad: (ad, error) {
          ad.dispose();
          _nativeAd = null;
          if (mounted) {
            setState(() {
              _isLoaded = false;
            });
          }
        },
      ),
      nativeTemplateStyle: NativeTemplateStyle(
        templateType: widget.templateType,
        mainBackgroundColor: bgColor,
        cornerRadius: 12.0,
        callToActionTextStyle: NativeTemplateTextStyle(
          textColor: Colors.white,
          backgroundColor: AppColors.primaryBlue,
          style: NativeTemplateFontStyle.bold,
          size: 14.0,
        ),
        primaryTextStyle: NativeTemplateTextStyle(
          textColor: primaryText,
          backgroundColor: bgColor,
          style: NativeTemplateFontStyle.bold,
          size: 14.0,
        ),
        secondaryTextStyle: NativeTemplateTextStyle(
          textColor: secondaryText,
          backgroundColor: bgColor,
          style: NativeTemplateFontStyle.normal,
          size: 12.0,
        ),
        tertiaryTextStyle: NativeTemplateTextStyle(
          textColor: secondaryText,
          backgroundColor: bgColor,
          style: NativeTemplateFontStyle.normal,
          size: 11.0,
        ),
      ),
    );

    _nativeAd = ad;
    ad.load();
  }

  @override
  void dispose() {
    AdsService.instance.initializedNotifier.removeListener(_onAdsInitialized);
    _nativeAd?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AdsService.adsEnabled || !_isLoaded || _nativeAd == null) {
      return const SizedBox.shrink();
    }

    final isDark =
        _loadedForDark ?? (Theme.of(context).brightness == Brightness.dark);
    final isMedium = widget.templateType == TemplateType.medium;

    return Container(
      width: double.infinity,
      height: isMedium ? 340 : 108,
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.cardLight,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: AdWidget(ad: _nativeAd!),
    );
  }
}
