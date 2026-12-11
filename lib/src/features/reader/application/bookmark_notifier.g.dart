// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'bookmark_notifier.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

String _$bookmarkListHash() => r'6093c9d16af5e85d665c47083a7e1a3a9ccbb93e';

/// Copied from Dart SDK
class _SystemHash {
  _SystemHash._();

  static int combine(int hash, int value) {
    // ignore: parameter_assignments
    hash = 0x1fffffff & (hash + value);
    // ignore: parameter_assignments
    hash = 0x1fffffff & (hash + ((0x0007ffff & hash) << 10));
    return hash ^ (hash >> 6);
  }

  static int finish(int hash) {
    // ignore: parameter_assignments
    hash = 0x1fffffff & (hash + ((0x03ffffff & hash) << 3));
    // ignore: parameter_assignments
    hash = hash ^ (hash >> 11);
    return 0x1fffffff & (hash + ((0x00003fff & hash) << 15));
  }
}

abstract class _$BookmarkList
    extends BuildlessAutoDisposeAsyncNotifier<List<Bookmark>> {
  late final String fileHash;

  FutureOr<List<Bookmark>> build(
    String fileHash,
  );
}

/// 某一本书的书签列表状态。
///
/// Copied from [BookmarkList].
@ProviderFor(BookmarkList)
const bookmarkListProvider = BookmarkListFamily();

/// 某一本书的书签列表状态。
///
/// Copied from [BookmarkList].
class BookmarkListFamily extends Family<AsyncValue<List<Bookmark>>> {
  /// 某一本书的书签列表状态。
  ///
  /// Copied from [BookmarkList].
  const BookmarkListFamily();

  /// 某一本书的书签列表状态。
  ///
  /// Copied from [BookmarkList].
  BookmarkListProvider call(
    String fileHash,
  ) {
    return BookmarkListProvider(
      fileHash,
    );
  }

  @override
  BookmarkListProvider getProviderOverride(
    covariant BookmarkListProvider provider,
  ) {
    return call(
      provider.fileHash,
    );
  }

  static const Iterable<ProviderOrFamily>? _dependencies = null;

  @override
  Iterable<ProviderOrFamily>? get dependencies => _dependencies;

  static const Iterable<ProviderOrFamily>? _allTransitiveDependencies = null;

  @override
  Iterable<ProviderOrFamily>? get allTransitiveDependencies =>
      _allTransitiveDependencies;

  @override
  String? get name => r'bookmarkListProvider';
}

/// 某一本书的书签列表状态。
///
/// Copied from [BookmarkList].
class BookmarkListProvider
    extends AutoDisposeAsyncNotifierProviderImpl<BookmarkList, List<Bookmark>> {
  /// 某一本书的书签列表状态。
  ///
  /// Copied from [BookmarkList].
  BookmarkListProvider(
    String fileHash,
  ) : this._internal(
          () => BookmarkList()..fileHash = fileHash,
          from: bookmarkListProvider,
          name: r'bookmarkListProvider',
          debugGetCreateSourceHash:
              const bool.fromEnvironment('dart.vm.product')
                  ? null
                  : _$bookmarkListHash,
          dependencies: BookmarkListFamily._dependencies,
          allTransitiveDependencies:
              BookmarkListFamily._allTransitiveDependencies,
          fileHash: fileHash,
        );

  BookmarkListProvider._internal(
    super._createNotifier, {
    required super.name,
    required super.dependencies,
    required super.allTransitiveDependencies,
    required super.debugGetCreateSourceHash,
    required super.from,
    required this.fileHash,
  }) : super.internal();

  final String fileHash;

  @override
  FutureOr<List<Bookmark>> runNotifierBuild(
    covariant BookmarkList notifier,
  ) {
    return notifier.build(
      fileHash,
    );
  }

  @override
  Override overrideWith(BookmarkList Function() create) {
    return ProviderOverride(
      origin: this,
      override: BookmarkListProvider._internal(
        () => create()..fileHash = fileHash,
        from: from,
        name: null,
        dependencies: null,
        allTransitiveDependencies: null,
        debugGetCreateSourceHash: null,
        fileHash: fileHash,
      ),
    );
  }

  @override
  AutoDisposeAsyncNotifierProviderElement<BookmarkList, List<Bookmark>>
      createElement() {
    return _BookmarkListProviderElement(this);
  }

  @override
  bool operator ==(Object other) {
    return other is BookmarkListProvider && other.fileHash == fileHash;
  }

  @override
  int get hashCode {
    var hash = _SystemHash.combine(0, runtimeType.hashCode);
    hash = _SystemHash.combine(hash, fileHash.hashCode);

    return _SystemHash.finish(hash);
  }
}

mixin BookmarkListRef on AutoDisposeAsyncNotifierProviderRef<List<Bookmark>> {
  /// The parameter `fileHash` of this provider.
  String get fileHash;
}

class _BookmarkListProviderElement
    extends AutoDisposeAsyncNotifierProviderElement<BookmarkList,
        List<Bookmark>> with BookmarkListRef {
  _BookmarkListProviderElement(super.provider);

  @override
  String get fileHash => (origin as BookmarkListProvider).fileHash;
}
// ignore_for_file: type=lint
// ignore_for_file: subtype_of_sealed_class, invalid_use_of_internal_member, invalid_use_of_visible_for_testing_member
