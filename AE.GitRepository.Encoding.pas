{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}
Unit AE.GitRepository.Encoding;

Interface

Uses libgit2, AE.GitRepository.Context, System.SysUtils;

Procedure RegisterWorkTreeEncodingFilter(Const inContext: TAEGitRepositoryContext);
Procedure UnregisterWorkTreeEncodingFilter(Const inContext: TAEGitRepositoryContext);
Procedure RegisterWorkTreeEncodingContext(Const inRepository: Pgit_repository; Const inContext: TAEGitRepositoryContext);
Procedure UnregisterWorkTreeEncodingContext(Const inRepository: Pgit_repository);
Procedure SyncRepositoryEncodingPolicy(Const inRepository: Pgit_repository; Const inContext: TAEGitRepositoryContext);
Procedure InvalidateRepositoryEncodingStats(Const inRepository: Pgit_repository; Const inPath: String);
Procedure SetRepoEncodingOverride(Const inRepository: Pgit_repository; Const inPath: String; Const inBlobEncoding, inWorkTreeEncoding: TEncoding);
Procedure SetRepoBlobEncoding(Const inRepository: Pgit_repository; Const inPath: String; Const inEncoding: TEncoding);
Procedure SetRepoWorkTreeEncoding(Const inRepository: Pgit_repository; Const inPath: String; Const inEncoding: TEncoding);
Procedure ClearRepoEncodingOverrides(Const inRepository: Pgit_repository; Const inPath: String = '');
Function GetRepoBlobEncoding(Const inRepository: Pgit_repository; Const inPath: String): TEncoding;
Function GetRepoWorkTreeEncoding(Const inRepository: Pgit_repository; Const inPath: String): TEncoding;
Procedure BumpEncodingGeneration;
Function GetEncodingGeneration: Cardinal;
Function GetWorkTreeEncoding(Const inName: String): TEncoding;
Function GetGitBytesEncoding(Const inData: Pointer; Const inSize: NativeInt; Const inEncoding: TEncoding = nil): TEncoding;
Function DecodeGitBytes(Const inData: Pointer; Const inSize: NativeInt; Const inEncoding: TEncoding = nil): String;

Implementation

Uses System.Classes, System.Generics.Collections, System.Hash, System.IOUtils, System.SyncObjs,
     AE.GitRepository.TypeDef;

Type
  PEncodingFilter = ^TEncodingFilter;
  TEncodingFilter = Record
    version: Cardinal;
    attributes: PAnsiChar;
    initialize: Pointer;
    shutdown: Pointer;
    check: Pointer;
    apply: Pointer;
    stream: Pointer;
    cleanup: Pointer;
  End;

  PEncodingStream = ^TEncodingStream;
  TStreamWrite = Function(inStream: PEncodingStream; Const inBuffer: PAnsiChar; inLength: NativeUInt): Integer; Cdecl;
  TStreamClose = Function(inStream: PEncodingStream): Integer; Cdecl;
  TStreamFree = Procedure(inStream: PEncodingStream); Cdecl;
  TEncodingStream = Record
    write: TStreamWrite;
    close: TStreamClose;
    free: TStreamFree;
    next: PEncodingStream;
    data: TMemoryStream;
    payload: Pointer;
    failed: Boolean;
  End;

  PFilterPayload = ^TFilterPayload;
  TFilterPayload = Record
    blobencoding: TEncoding;
    worktreeencoding: TEncoding;
    repository: Pgit_repository;
    context: TAEGitRepositoryContext;
    path: String;
    mode: Integer;
    utf16bom: Boolean;
    bloboverride: Boolean;
    worktreeoverride: Boolean;
  End;

  TEncodingOverride = Class
    repository: Pgit_repository;
    workdir: String;
    path: String;
    blobencoding: TEncoding;
    worktreeencoding: TEncoding;
    Destructor Destroy; Override;
  End;

  // libgit2 only hands the repository pointer to the filter callbacks, so the
  // repository -> context mapping is required to reach the logging helpers.
  TEncodingContext = Class
    repository: Pgit_repository;
    context: TAEGitRepositoryContext;
  End;

  TRepositoryEncodingPolicy = Class
    _key: String;
    _pendingindexstamp: String;
    _pendingprefixes: TStringList;
    _snapshot: TDictionary<String, String>;
    Constructor Create;
    Destructor Destroy; Override;
  End;

Function git_filter_register(Const name: PAnsiChar; filter: PEncodingFilter; priority: Integer): Integer; Cdecl; External libgit2_dll;
Function git_filter_unregister(Const name: PAnsiChar): Integer; Cdecl; External libgit2_dll;
Function git_filter_source_repo(Const source: Pointer): Pgit_repository; Cdecl; External libgit2_dll;
Function git_filter_source_path(Const source: Pointer): PAnsiChar; Cdecl; External libgit2_dll;
Function git_filter_source_mode(Const source: Pointer): Integer; Cdecl; External libgit2_dll;
Procedure git_error_set_str(errorclass: Integer; Const message: PAnsiChar); Cdecl; External libgit2_dll;

Const
  FilterName = 'ae-working-tree-encoding';
  FilterAttributes = 'working-tree-encoding';

Var
  EncodingFilter: TEncodingFilter;
  EncodingFilterContext: TAEGitRepositoryContext;
  EncodingGeneration: Cardinal;
  FilterRegistered: Boolean;
  Overrides: TObjectList<TEncodingOverride>;
  Contexts: TObjectList<TEncodingContext>;
  Policies: TObjectList<TRepositoryEncodingPolicy>;
  OverrideLock: TCriticalSection;

Procedure LogLibGit2Call(Const inContext: TAEGitRepositoryContext; Const inMethod: String);
Begin
  If Assigned(inContext) Then
    inContext.DoLibGit2Call(inMethod);
End;

Function HandleGitOutput(Const inContext: TAEGitRepositoryContext; Const inMethod: String;
  Const inCommandResult: Integer; Const inAcceptableErrorCodes: TAEGitErrorCodes = []): Boolean;
Begin
  If Assigned(inContext) Then
  Begin
    Result := inContext.HandleLibGit2Output(inMethod, inCommandResult, inAcceptableErrorCodes);

    Exit;
  End;

  Result := inCommandResult >= 0;

  If Not Result And (inAcceptableErrorCodes = []) Then
    Raise EEncodingError.Create('Unable to read indexed content');
End;

Function HandleGitBool(Const inContext: TAEGitRepositoryContext; Const inMethod: String; Const inCommandResult: Boolean): Boolean;
Begin
  If Assigned(inContext) Then
  Begin
    Result := inContext.HandleLibGit2Bool(inMethod, inCommandResult);

    Exit;
  End;

  Result := inCommandResult;
End;

Function FindWorkTreeEncodingContext(Const inRepository: Pgit_repository): TAEGitRepositoryContext;
Var
  i: Integer;
Begin
  Result := nil;

  If Not Assigned(inRepository) Then
    Exit;

  OverrideLock.Acquire;
  Try
    For i := 0 To Contexts.Count - 1 Do
      If Contexts[i].repository = inRepository Then
      Begin
        Result := Contexts[i].context;

        Break;
      End;

    If Not Assigned(Result) Then
      Result := EncodingFilterContext;
  Finally
    OverrideLock.Release;
  End;
End;

Function EqualBytes(Const left, right: TBytes): Boolean;
Begin
  Result := Length(left) = Length(right);
  If Result And (Length(left) > 0) Then
    Result := CompareMem(@left[0], @right[0], Length(left));
End;

Function TryDecodeBytes(Const inBytes: TBytes; Const inEncoding: TEncoding; Out outText: String): Boolean;
Begin
  Try
    outText := inEncoding.GetString(inBytes);

    Result := EqualBytes(inBytes, inEncoding.GetBytes(outText));
  Except
    On E: EEncodingError Do
      Result := False;
  End;
End;

Function ResolveGitEncoding(Const inBytes: TBytes; Const inEncoding: TEncoding; Out outText: String): TEncoding;
Begin
  Result := inEncoding;

  If Not Assigned(Result) Then
    Result := TEncoding.UTF8;

  If TryDecodeBytes(inBytes, Result, outText) Then
    Exit;

  If (Result.CodePage <> TEncoding.UTF8.CodePage) And TryDecodeBytes(inBytes, TEncoding.UTF8, outText) Then
  Begin
    Result := TEncoding.UTF8;

    Exit;
  End;

  If (Result.CodePage <> TEncoding.Default.CodePage) And TryDecodeBytes(inBytes, TEncoding.Default, outText) Then
  Begin
    Result := TEncoding.Default;

    Exit;
  End;

  Raise EEncodingError.Create('Content cannot be decoded without losing data');
End;

Function GetGitBytesEncoding(Const inData: Pointer; Const inSize: NativeInt; Const inEncoding: TEncoding): TEncoding;
Var
  bytes: TBytes;
  text: String;
Begin
  SetLength(bytes, inSize);

  If inSize > 0 Then
    Move(inData^, bytes[0], inSize);

  Result := ResolveGitEncoding(bytes, inEncoding, text);
End;

Function DecodeGitBytes(Const inData: Pointer; Const inSize: NativeInt; Const inEncoding: TEncoding): String;
Var
  bytes: TBytes;
Begin
  SetLength(bytes, inSize);

  If inSize > 0 Then
    Move(inData^, bytes[0], inSize);

  ResolveGitEncoding(bytes, inEncoding, Result);
End;

Function FilterError(Const inContext: TAEGitRepositoryContext; Const inMessage: String): Integer;
Begin
  git_error_set_str(GIT_ERROR_FILTER, PAnsiChar(UTF8String(inMessage)));

  LogLibGit2Call(inContext, 'git_error_set_str');

  Result := -1;
End;

Destructor TEncodingOverride.Destroy;
Begin
  FreeAndNil(blobencoding);
  FreeAndNil(worktreeencoding);

  inherited;
End;

Constructor TRepositoryEncodingPolicy.Create;
Begin
  inherited;

  _key := '';
  _pendingindexstamp := '';
  _pendingprefixes := TStringList.Create;
  _pendingprefixes.CaseSensitive := False;
  _pendingprefixes.Duplicates := dupIgnore;
  _snapshot := TDictionary<String, String>.Create;
End;

Destructor TRepositoryEncodingPolicy.Destroy;
Begin
  FreeAndNil(_pendingprefixes);
  FreeAndNil(_snapshot);

  inherited;
End;

Function FindEncodingOverride(Const inRepository: Pgit_repository; Const inPath: String): Integer;
Var
  i: Integer;
Begin
  Result := -1;

  If Not Assigned(inRepository) Then
    Exit;

  For i := 0 To Overrides.Count - 1 Do
    If (Overrides[i].repository = inRepository) And (Overrides[i].path = inPath) Then
    Begin
      Result := i;

      Exit;
    End;
End;

Procedure BumpEncodingGeneration;
Begin
  OverrideLock.Acquire;
  Try
    Inc(EncodingGeneration);
  Finally
    OverrideLock.Release;
  End;
End;

Function GetEncodingGeneration: Cardinal;
Begin
  OverrideLock.Acquire;
  Try
    Result := EncodingGeneration;
  Finally
    OverrideLock.Release;
  End;
End;

Procedure UpdateEncodingOverride(Const inRepository: Pgit_repository; Const inPath: String; Const inBlobEncoding: TEncoding; Const inSetBlob: Boolean; Const inWorkTreeEncoding: TEncoding; Const inSetWorkTree: Boolean);
Var
  item: TEncodingOverride;
  context: TAEGitRepositoryContext;
  workdir: PAnsiChar;
  i: Integer;
Begin
  If Not Assigned(inRepository) Then
    Exit;

  context := FindWorkTreeEncodingContext(inRepository);

  OverrideLock.Acquire;
  Try
    i := FindEncodingOverride(inRepository, inPath);

    If i < 0 Then
    Begin
      If (Not inSetBlob Or Not Assigned(inBlobEncoding)) And (Not inSetWorkTree Or Not Assigned(inWorkTreeEncoding)) Then
      Begin
        Inc(EncodingGeneration);

        Exit;
      End;

      item := TEncodingOverride.Create;

      item.repository := inRepository;
      item.path := inPath;

      workdir := git_repository_workdir(inRepository);

      If Assigned(workdir) Then
        item.workdir := String(UTF8String(workdir));

      LogLibGit2Call(context, 'git_repository_workdir');

      Overrides.Add(item);
    End
    Else
      item := Overrides[i];

    If inSetBlob Then
    Begin
      FreeAndNil(item.blobencoding);

      If Assigned(inBlobEncoding) Then
        item.blobencoding := TEncoding.GetEncoding(inBlobEncoding.CodePage);
    End;

    If inSetWorkTree Then
    Begin
      FreeAndNil(item.worktreeencoding);

      If Assigned(inWorkTreeEncoding) Then
        item.worktreeencoding := TEncoding.GetEncoding(inWorkTreeEncoding.CodePage);
    End;

    If Not Assigned(item.blobencoding) And Not Assigned(item.worktreeencoding) Then
      Overrides.Delete(Overrides.IndexOf(item));

    Inc(EncodingGeneration);
  Finally
    OverrideLock.Release;
  End;

  InvalidateRepositoryEncodingStats(inRepository, inPath);
End;

Procedure SetRepoEncodingOverride(Const inRepository: Pgit_repository; Const inPath: String;
  Const inBlobEncoding, inWorkTreeEncoding: TEncoding);
Begin
  UpdateEncodingOverride(inRepository, inPath, inBlobEncoding, True, inWorkTreeEncoding, True);
End;

Procedure SetRepoBlobEncoding(Const inRepository: Pgit_repository; Const inPath: String;
  Const inEncoding: TEncoding);
Begin
  UpdateEncodingOverride(inRepository, inPath, inEncoding, True, nil, False);
End;

Procedure SetRepoWorkTreeEncoding(Const inRepository: Pgit_repository; Const inPath: String;
  Const inEncoding: TEncoding);
Begin
  UpdateEncodingOverride(inRepository, inPath, nil, False, inEncoding, True);
End;

Procedure ClearRepoEncodingOverrides(Const inRepository: Pgit_repository; Const inPath: String);
Var
  i: Integer;
  changed: Boolean;
Begin
  If Not Assigned(inRepository) Then
    Exit;

  changed := False;

  OverrideLock.Acquire;
  Try
    For i := Overrides.Count - 1 DownTo 0 Do
      If (Overrides[i].repository = inRepository) And
        (inPath.IsEmpty Or (Overrides[i].path = inPath)) Then
      Begin
        Overrides.Delete(i);

        changed := True;
      End;

    If changed Then
      Inc(EncodingGeneration);
  Finally
    OverrideLock.Release;
  End;

  If changed Then
    InvalidateRepositoryEncodingStats(inRepository, inPath);
End;

Function GetRepoBlobEncoding(Const inRepository: Pgit_repository; Const inPath: String): TEncoding;
Var
  i: Integer;
Begin
  Result := nil;

  OverrideLock.Acquire;
  Try
    i := FindEncodingOverride(inRepository, inPath);

    If i >= 0 Then
      Result := Overrides[i].blobencoding;
  Finally
    OverrideLock.Release;
  End;
End;

Function GetRepoWorkTreeEncoding(Const inRepository: Pgit_repository; Const inPath: String): TEncoding;
Var
  i: Integer;
Begin
  Result := nil;

  OverrideLock.Acquire;
  Try
    i := FindEncodingOverride(inRepository, inPath);

    If i >= 0 Then
      Result := Overrides[i].worktreeencoding;
  Finally
    OverrideLock.Release;
  End;
End;

Function GetWorkTreeEncoding(Const inName: String): TEncoding;
Var
  normalized: String;
Begin
  normalized := inName.Replace('-', '').Replace('_', '');

  If SameText(normalized, 'UTF16') Or SameText(normalized, 'UTF16LE') Then
    Result := TEncoding.GetEncoding(1200)
  Else If SameText(normalized, 'UTF16BE') Then
    Result := TEncoding.GetEncoding(1201)
  Else
    Result := TEncoding.GetEncoding(inName);
End;

Function FilterCheck(inFilter: PEncodingFilter; outPayload: PPointer; inSource: Pointer; inValues: PPAnsiChar): Integer; Cdecl;
Var
  payload: PFilterPayload;
  value: PAnsiChar;
  repository: Pgit_repository;
  context: TAEGitRepositoryContext;
  name, path, normalized: String;
  blobencoding, worktreeencoding, defaultencoding: TEncoding;
  hasvalue: Boolean;
Begin
  Result := GIT_PASSTHROUGH;
  context := nil;
  Try
    repository := git_filter_source_repo(inSource);
    context := FindWorkTreeEncodingContext(repository);

    LogLibGit2Call(context, 'git_filter_source_repo');

    path := String(UTF8String(git_filter_source_path(inSource)));

    LogLibGit2Call(context, 'git_filter_source_path');

    If Assigned(inValues) Then
      value := inValues^
    Else
      value := nil;

    hasvalue := HandleGitBool(context, 'git_attr_has_value', git_attr_has_value(value));

    If hasvalue Then
      name := String(UTF8String(value))
    Else
      name := '';

    blobencoding := GetRepoBlobEncoding(repository, path);
    worktreeencoding := GetRepoWorkTreeEncoding(repository, path);

    defaultencoding := nil;

    If Assigned(context) Then
      defaultencoding := context.GetDefaultBlobEncoding;

    If Not hasvalue And Not Assigned(blobencoding) And Not Assigned(worktreeencoding) And Not Assigned(defaultencoding) Then
      Exit;

    New(payload);

    payload.blobencoding := nil;
    payload.worktreeencoding := nil;
    payload.utf16bom := False;
    Try
      payload.path := path;
      payload.repository := repository;
      payload.context := context;
      payload.mode := git_filter_source_mode(inSource);
      payload.bloboverride := Assigned(blobencoding) Or Assigned(defaultencoding);
      payload.worktreeoverride := Assigned(worktreeencoding);

      LogLibGit2Call(context, 'git_filter_source_mode');

      If Assigned(blobencoding) Then
        payload.blobencoding := TEncoding.GetEncoding(blobencoding.CodePage)
      Else If Assigned(defaultencoding) Then
        payload.blobencoding := TEncoding.GetEncoding(defaultencoding.CodePage)
      Else
        payload.blobencoding := TEncoding.GetEncoding(TEncoding.UTF8.CodePage);

      If Assigned(worktreeencoding) Then
        payload.worktreeencoding := TEncoding.GetEncoding(worktreeencoding.CodePage)
      Else If hasvalue Then
      Begin
        normalized := name.Replace('-', '').Replace('_', '');
        payload.utf16bom := SameText(normalized, 'UTF16');
        payload.worktreeencoding := GetWorkTreeEncoding(name);
      End
      Else
        payload.worktreeencoding := TEncoding.GetEncoding(payload.blobencoding.CodePage);

      outPayload^ := payload;

      Result := 0;
    Except
      payload.blobencoding.Free;
      payload.worktreeencoding.Free;

      Dispose(payload);

      Raise;
    End;
  Except
    On E: Exception Do
      Result := FilterError(context, 'Encoding filter for ' + path + ': ' + E.Message);
  End;
End;

Function IndexedContentIsCanonical(Const inPayload: PFilterPayload; Const inIndexed: TBytes): Boolean;
Var
  text: String;
  workbytes: TBytes;
Begin
  Result := False;

  If Not TryDecodeBytes(inIndexed, inPayload.blobencoding, text) Then
    Exit;

  Try
    workbytes := inPayload.worktreeencoding.GetBytes(text);
  Except
    On E: EEncodingError Do
    Begin
      Result := False;

      Exit;
    End;
  End;

  Result := inPayload.worktreeencoding.GetString(workbytes) = text;
End;

Function IndexedEntryMatchesHead(Const inPayload: PFilterPayload; Const inEntry: Pgit_index_entry): Boolean;
Var
  headobject: Pgit_object;
  treeentry: Pgit_tree_entry;
  oidptr: Pgit_oid;
  rc: Integer;
  pathutf8: UTF8String;
Begin
  Result := False;
  headobject := nil;
  pathutf8 := UTF8String(inPayload.path);
  rc := git_revparse_single(@headobject, inPayload.repository, 'HEAD^{tree}');

  If Not HandleGitOutput(inPayload.context, 'git_revparse_single', rc, [geNotFound, geUnbornBranch]) Then
    Exit;

  Try
    treeentry := nil;
    rc := git_tree_entry_bypath(@treeentry, Pgit_tree(headobject), PAnsiChar(pathutf8));

    If Not HandleGitOutput(inPayload.context, 'git_tree_entry_bypath', rc, [geNotFound]) Then
      Exit;

    Try
      oidptr := git_tree_entry_id(treeentry);
      LogLibGit2Call(inPayload.context, 'git_tree_entry_id');
      rc := git_oid_cmp(oidptr, @inEntry.id);
      LogLibGit2Call(inPayload.context, 'git_oid_cmp');
      Result := rc = 0;
    Finally
      git_tree_entry_free(treeentry);
      LogLibGit2Call(inPayload.context, 'git_tree_entry_free');
    End;
  Finally
    git_object_free(headobject);
    LogLibGit2Call(inPayload.context, 'git_object_free');
  End;
End;

Function MatchesIndexedContent(Const inPayload: PFilterPayload; Const inBytes: TBytes; Out outBytes: TBytes): Boolean;
Var
  idx: Pgit_index;
  entry: Pgit_index_entry;
  blob: Pgit_blob;
  rawsize: git_object_size_t;
  i, j: Integer;
  textattr, eolattr: PAnsiChar;
  textvalue: Integer;
Begin
  Result := False;

  If Not Assigned(inPayload.repository) Then
    Exit;

  HandleGitOutput(inPayload.context, 'git_repository_index', git_repository_index(@idx, inPayload.repository));
  Try
    entry := git_index_get_bypath(idx, PAnsiChar(UTF8String(inPayload.path)), 0);

    LogLibGit2Call(inPayload.context, 'git_index_get_bypath');

    If Not Assigned(entry) Then
      Exit;

    HandleGitOutput(inPayload.context, 'git_blob_lookup', git_blob_lookup(@blob, inPayload.repository, @entry.id));
    Try
      rawsize := git_blob_rawsize(blob);

      LogLibGit2Call(inPayload.context, 'git_blob_rawsize');

      If rawsize > NativeUInt(Length(inBytes)) Then
        Exit;

      SetLength(outBytes, Integer(rawsize));

      If rawsize > 0 Then
      Begin
        Move(git_blob_rawcontent(blob)^, outBytes[0], Integer(rawsize));

        LogLibGit2Call(inPayload.context, 'git_blob_rawcontent');
      End;

      // Only preserve legacy content when the indexed blob is itself
      // noncanonical under the declared blob/work-tree encodings. A canonical
      // normalized blob whose working file was deliberately written in the
      // wrong encoding must still be reported as modified.
      If Not inPayload.utf16bom And IndexedContentIsCanonical(inPayload, outBytes) Then
        Exit;

      // Legacy compatibility only applies to a committed legacy blob, not to
      // a staged blob whose working-tree interpretation must stay visible.
      If Not inPayload.utf16bom And Not IndexedEntryMatchesHead(inPayload, entry) Then
        Exit;

      If EqualBytes(inBytes, outBytes) Then
      Begin
        Result := True;

        Exit;
      End;

      HandleGitOutput(inPayload.context, 'git_attr_get', git_attr_get(@textattr, inPayload.repository, GIT_ATTR_CHECK_FILE_THEN_INDEX, PAnsiChar(UTF8String(inPayload.path)), 'text'));

      HandleGitOutput(inPayload.context, 'git_attr_get', git_attr_get(@eolattr, inPayload.repository, GIT_ATTR_CHECK_FILE_THEN_INDEX, PAnsiChar(UTF8String(inPayload.path)), 'eol'));

      textvalue := git_attr_value(textattr);

      LogLibGit2Call(inPayload.context, 'git_attr_value');

      If (textvalue <> GIT_ATTR_VALUE_TRUE) And ((textvalue = GIT_ATTR_VALUE_FALSE) Or Not HandleGitBool(inPayload.context, 'git_attr_has_value', git_attr_has_value(eolattr)) Or
        (Not SameText(String(UTF8String(eolattr)), 'lf') And Not SameText(String(UTF8String(eolattr)), 'crlf'))) Then
        Exit;

      i := 0;
      j := 0;

      While (i < Length(inBytes)) And (j < Length(outBytes)) Do
      Begin
        If (inBytes[i] = 13) And (i + 1 < Length(inBytes)) And (inBytes[i + 1] = 10) Then
          Inc(i);

        If inBytes[i] <> outBytes[j] Then
          Exit;

        Inc(i);
        Inc(j);
      End;

      Result := (i = Length(inBytes)) And (j = Length(outBytes));
    Finally
      git_blob_free(blob);

      LogLibGit2Call(inPayload.context, 'git_blob_free');
    End;
  Finally
    git_index_free(idx);

    LogLibGit2Call(inPayload.context, 'git_index_free');
  End;
End;

Function ConvertContent(Const inPayload: PFilterPayload; Const inBytes: TBytes): TBytes;
Var
  sourceencoding: TEncoding;
  bytes, legacybytes: TBytes;
  text, decodedtext: String;
  bom: Integer;
Begin
  Result := [];

  If Length(inBytes) = 0 Then
    Exit;

  // Nothing to convert when both sides use the same encoding. This also keeps
  // legacy repositories without a working-tree-encoding attribute byte-exact.
  If (inPayload.blobencoding.CodePage = inPayload.worktreeencoding.CodePage) And Not inPayload.utf16bom Then
  Begin
    Result := Copy(inBytes);

    Exit;
  End;

  bom := 0;

  If inPayload.mode = GIT_FILTER_TO_ODB Then
  Begin
    // Work tree bytes -> text -> blob bytes
    sourceencoding := inPayload.worktreeencoding;

    If inPayload.utf16bom Then
    Begin
      If (Length(inBytes) < 2) Or Not (((inBytes[0] = $FF) And (inBytes[1] = $FE)) Or ((inBytes[0] = $FE) And (inBytes[1] = $FF))) Then
      Begin
        If Not inPayload.worktreeoverride And MatchesIndexedContent(inPayload, inBytes, Result) Then
          Exit;

        Raise EEncodingError.Create('UTF-16 content must begin with a byte order mark');
      End;

      bom := 2;

      If inBytes[0] = $FE Then
        sourceencoding := TEncoding.BigEndianUnicode;
    End
    Else If (sourceencoding.CodePage = 1200) Or (sourceencoding.CodePage = 1201) Then
      If (Length(inBytes) >= 2) And (((inBytes[0] = $FF) And (inBytes[1] = $FE)) Or ((inBytes[0] = $FE) And (inBytes[1] = $FF))) Then
        Raise EEncodingError.Create('A byte order mark is not allowed for UTF-16LE or UTF-16BE');

    If Length(inBytes) = bom Then
      text := ''
    Else
      text := DecodeGitBytes(@inBytes[bom], Length(inBytes) - bom, sourceencoding);

    bytes := inPayload.blobencoding.GetBytes(text);

    If inPayload.blobencoding.GetString(bytes) <> text Then
      Raise EEncodingError.Create('Content cannot be represented in the blob encoding');

    // Legacy repositories can contain work-tree-encoded bytes directly in
    // the ODB while the attribute declares working-tree-encoding. Preserve
    // those bytes when they are unchanged relative to the indexed blob
    // (raw or EOL-equivalent for a text/eol=lf|crlf path) so unchanged data
    // is not reported as modified or normalized by a stat-cache refresh.
    // Explicit encoding policy wins over this compatibility extension.
    If Not inPayload.bloboverride And Not inPayload.worktreeoverride And Not inPayload.utf16bom Then
      If MatchesIndexedContent(inPayload, inBytes, legacybytes) Then
      Begin
        Result := legacybytes;

        Exit;
      End;

    Result := bytes;
  End
  Else
  Begin
    // Blob bytes -> text -> work tree bytes
    // For undeclared legacy blobs that are not valid UTF-8 but are valid in
    // the declared working-tree encoding, keep the stored bytes instead of
    // relying on the machine's ANSI fallback decoding.
    If Not inPayload.bloboverride And Not inPayload.worktreeoverride And Not inPayload.utf16bom And
      (inPayload.blobencoding.CodePage = TEncoding.UTF8.CodePage) And
      (inPayload.worktreeencoding.CodePage <> TEncoding.UTF8.CodePage) And
      Not TryDecodeBytes(inBytes, TEncoding.UTF8, decodedtext) And
      TryDecodeBytes(inBytes, inPayload.worktreeencoding, decodedtext) Then
    Begin
      Result := Copy(inBytes);

      Exit;
    End;

    Try
      text := DecodeGitBytes(@inBytes[0], Length(inBytes), inPayload.blobencoding);
      bytes := inPayload.worktreeencoding.GetBytes(text);
    Except
      On E: EEncodingError Do
      Begin
        // Incompatible stored source data: preserve the original bytes
        // instead of replacing or losing content during checkout.
        Result := Copy(inBytes);

        Exit;
      End;
    End;

    If inPayload.worktreeencoding.GetString(bytes) <> text Then
    Begin
      // Unrepresentable source data in the declared working-tree encoding.
      // Keep the stored bytes intact rather than writing replacement data.
      Result := Copy(inBytes);

      Exit;
    End;

    If inPayload.utf16bom Then
    Begin
      SetLength(Result, Length(bytes) + 2);

      Result[0] := $FF;
      Result[1] := $FE;

      If Length(bytes) > 0 Then
        Move(bytes[0], Result[2], Length(bytes));
    End
    Else
      Result := bytes;
  End;
End;

Function StreamContext(Const inStream: PEncodingStream): TAEGitRepositoryContext;
Begin
  Result := nil;

  If Assigned(inStream) And Assigned(inStream.payload) Then
    Result := PFilterPayload(inStream.payload).context;
End;

Function StreamWrite(inStream: PEncodingStream; Const inBuffer: PAnsiChar; inLength: NativeUInt): Integer; Cdecl;
Begin
  Try
    If inLength > NativeUInt(High(Integer)) Then
      Raise EEncodingError.Create('Encoding input is too large');

    If inLength > 0 Then
      inStream.data.WriteBuffer(inBuffer^, Integer(inLength));

    Result := 0;
  Except
    On E: Exception Do
    Begin
      inStream.failed := True;

      Result := FilterError(StreamContext(inStream), 'Encoding filter: ' + E.Message);
    End;
  End;
End;

Function StreamClose(inStream: PEncodingStream): Integer; Cdecl;
Var
  input, output: TBytes;
  payload: PFilterPayload;
  error: Pgit_error;
  msg: String;
Begin
  payload := PFilterPayload(inStream.payload);
  Try
    If inStream.failed Then
    Begin
      inStream.next.close(inStream.next);

      Result := FilterError(payload.context, 'Encoding filter for ' + payload.path + ': input stream failed');

      Exit;
    End;

    If inStream.data.Size > High(Integer) Then
      Raise EEncodingError.Create('Encoding input is too large');

    SetLength(input, Integer(inStream.data.Size));

    If Length(input) > 0 Then
      Move(inStream.data.Memory^, input[0], Length(input));

    output := ConvertContent(payload, input);

    If Length(output) > 0 Then
    Begin
      Result := inStream.next.write(inStream.next, PAnsiChar(@output[0]), Length(output));

      If Result < 0 Then
      Begin
        error := git_error_last;

        LogLibGit2Call(payload.context, 'git_error_last');

        If Assigned(error) Then
          msg := String(UTF8String(error.message))
        Else
          msg := 'Output stream failed';

        inStream.next.close(inStream.next);

        Result := FilterError(payload.context, 'Encoding filter for ' + payload.path + ': ' + msg);

        Exit;
      End;
    End;

    Result := inStream.next.close(inStream.next);
  Except
    On E: Exception Do
    Begin
      inStream.next.close(inStream.next);

      Result := FilterError(payload.context, 'Encoding filter for ' + payload.path + ': ' + E.Message);
    End;
  End;
End;

Procedure StreamFree(inStream: PEncodingStream); Cdecl;
Begin
  inStream.data.Free;

  Dispose(inStream);
End;

Function FilterStream(outStream: PPointer; inFilter: PEncodingFilter; inPayload: PPointer; inSource: Pointer; inNext: PEncodingStream): Integer; Cdecl;
Var
  stream: PEncodingStream;
  context: TAEGitRepositoryContext;
Begin
  context := nil;

  If Assigned(inPayload) And Assigned(inPayload^) Then
    context := PFilterPayload(inPayload^).context;

  Try
    New(stream);
    Try
      stream.write := StreamWrite;
      stream.close := StreamClose;
      stream.free := StreamFree;
      stream.next := inNext;
      stream.payload := inPayload^;
      stream.failed := False;
      stream.data := TMemoryStream.Create;

      outStream^ := stream;
    Except
      Dispose(stream);

      Raise;
    End;

    Result := 0;
  Except
    On E: Exception Do
      Result := FilterError(context, 'Encoding filter: ' + E.Message);
  End;
End;

Procedure FilterCleanup(inFilter: PEncodingFilter; inPayload: Pointer); Cdecl;
Var
  payload: PFilterPayload;
Begin
  payload := PFilterPayload(inPayload);

  If Assigned(payload) Then
  Begin
    payload.blobencoding.Free;
    payload.worktreeencoding.Free;

    Dispose(payload);
  End;
End;

Procedure RegisterWorkTreeEncodingFilter(Const inContext: TAEGitRepositoryContext);
Var
  error: Pgit_error;
  commandresult: Integer;
Begin
  If Assigned(inContext) Then
    EncodingFilterContext := inContext;

  If FilterRegistered Then
    Exit;

  {$MESSAGE 'Remove the working-tree-encoding filter when libgit2 supports it natively'}

  FillChar(EncodingFilter, SizeOf(EncodingFilter), 0);

  EncodingFilter.version := 1;
  EncodingFilter.attributes := FilterAttributes;
  EncodingFilter.check := @FilterCheck;
  EncodingFilter.stream := @FilterStream;
  EncodingFilter.cleanup := @FilterCleanup;

  commandresult := git_filter_register(FilterName, @EncodingFilter, 200);

  If Assigned(inContext) Then
    inContext.HandleLibGit2Output('git_filter_register', commandresult)
  Else If commandresult < 0 Then
  Begin
    error := git_error_last;

    If Assigned(error) Then
      Raise Exception.Create('Unable to register the working-tree-encoding filter: ' + String(UTF8String(error.message)))
    Else
      Raise Exception.Create('Unable to register the working-tree-encoding filter');
  End;

  FilterRegistered := commandresult >= 0;
End;

Procedure UnregisterWorkTreeEncodingFilter(Const inContext: TAEGitRepositoryContext);
Var
  error: Pgit_error;
  commandresult: Integer;
Begin
  If Not FilterRegistered Then
    Exit;

  commandresult := git_filter_unregister(FilterName);

  If Assigned(inContext) Then
    inContext.HandleLibGit2Output('git_filter_unregister', commandresult)
  Else If commandresult < 0 Then
  Begin
    error := git_error_last;

    If Assigned(error) Then
      Raise Exception.Create('Unable to unregister the working-tree-encoding filter: ' + String(UTF8String(error.message)))
    Else
      Raise Exception.Create('Unable to unregister the working-tree-encoding filter');
  End;

  // The filter is unregistered at this point, whether or not libgit2 reported
  // success (a failure here normally means it was already gone). Keeping the
  // flag at True made the next repository believe the filter was still
  // installed, so it skipped registration and later failed to unregister.
  FilterRegistered := False;
End;

Function RepositoryPolicyKey(Const inContext: TAEGitRepositoryContext; Const inRepository: Pgit_repository): String;
Var
  workdir: PAnsiChar;
  path: String;
Begin
  Result := '';

  If Not Assigned(inRepository) Then
    Exit;

  workdir := git_repository_workdir(inRepository);
  LogLibGit2Call(inContext, 'git_repository_workdir');

  If Assigned(workdir) Then
    path := String(UTF8String(workdir))
  Else
  Begin
    workdir := git_repository_path(inRepository);
    LogLibGit2Call(inContext, 'git_repository_path');

    If Assigned(workdir) Then
      path := String(UTF8String(workdir));
  End;

  If path.IsEmpty Then
    Exit;

  Result := TPath.GetFullPath(path).TrimRight(['\', '/']).ToLower;
End;

Function FindRepositoryPolicy(Const inKey: String): TRepositoryEncodingPolicy;
Var
  policy: TRepositoryEncodingPolicy;
Begin
  Result := nil;

  For policy In Policies Do
    If policy._key = inKey Then
    Begin
      Result := policy;

      Exit;
    End;
End;

Function FileFingerprint(Const inPath: String): String;
Begin
  If Not FileExists(inPath) Then
  Begin
    Result := 'M';

    Exit;
  End;

  Try
    Result := 'F:' + IntToStr(TFile.GetSize(inPath)) + ':' + THashSHA2.GetHashStringFromFile(inPath);
  Except
    On E: Exception Do
      Result := 'E:' + E.Message;
  End;
End;

Procedure AddPolicySnapshotEntry(Const inSnapshot: TDictionary<String, String>; Const inKey, inValue: String);
Begin
  inSnapshot.AddOrSetValue(inKey, inValue);
End;

Procedure SnapshotWorkTreeAttributes(Const inSnapshot: TDictionary<String, String>; Const inDir, inRelative: String);
Var
  search: TSearchRec;
  found: Integer;
  attributespath, childdir, relativepath: String;
Begin
  attributespath := TPath.Combine(inDir, '.gitattributes');

  If FileExists(attributespath) Then
    AddPolicySnapshotEntry(inSnapshot, 'wt:' + inRelative + '.gitattributes', FileFingerprint(attributespath));

  found := FindFirst(TPath.Combine(inDir, '*'), faDirectory, search);

  If found <> 0 Then
    Exit;

  Try
    Repeat
      If (search.Name <> '.') And (search.Name <> '..') And ((search.Attr And faDirectory) <> 0) Then
      Begin
        If SameText(search.Name, '.git') Or ((search.Attr And $400) <> 0) Then
          Continue;

        childdir := TPath.Combine(inDir, search.Name);

        // Do not descend into nested repositories/submodules; their
        // attributes do not apply to this work tree.
        If FileExists(TPath.Combine(childdir, '.git')) Or TDirectory.Exists(TPath.Combine(childdir, '.git')) Then
          Continue;

        relativepath := inRelative + search.Name + '/';
        SnapshotWorkTreeAttributes(inSnapshot, childdir, relativepath);
      End;
    Until FindNext(search) <> 0;
  Finally
    FindClose(search);
  End;
End;

Procedure SnapshotIndexAttributes(Const inContext: TAEGitRepositoryContext;
  Const inSnapshot: TDictionary<String, String>; Const inRepository: Pgit_repository);
Var
  idx: Pgit_index;
  entry: Pgit_index_entry;
  count, a: Integer;
  path, name: String;
  slash: Integer;
  rc: Integer;
  sha: Array[0..GIT_OID_SHA1_HEXSIZE + 1] Of AnsiChar;
Begin
  idx := nil;
  rc := git_repository_index(@idx, inRepository);

  If Not HandleGitOutput(inContext, 'git_repository_index', rc, [geError, geNotFound]) Or Not Assigned(idx) Then
    Exit;

  Try
    count := Integer(git_index_entrycount(idx));
    LogLibGit2Call(inContext, 'git_index_entrycount');

    For a := 0 To count - 1 Do
    Begin
      entry := git_index_get_byindex(idx, a);
      LogLibGit2Call(inContext, 'git_index_get_byindex');

      If Not Assigned(entry) Then
        Continue;

      path := String(UTF8String(entry.path));
      slash := path.LastIndexOf('/');

      If slash < 0 Then
        name := path
      Else
        name := path.Substring(slash + 1);

      If Not SameText(name, '.gitattributes') Then
        Continue;

      FillChar(sha, SizeOf(sha), 0);
      git_oid_tostr(@sha[0], SizeOf(sha), @entry^.id);
      LogLibGit2Call(inContext, 'git_oid_tostr');
      AddPolicySnapshotEntry(inSnapshot, 'idx:' + path, String(UTF8String(sha)));
    End;
  Finally
    git_index_free(idx);
    LogLibGit2Call(inContext, 'git_index_free');
  End;
End;

Function ResolveConfigFilePath(Const inValue, inWorkDir: String): String;
Begin
  Result := inValue;

  If Result.StartsWith('~/') Then
    Result := TPath.Combine(GetEnvironmentVariable('USERPROFILE'), Result.Substring(2))
  Else If Not TPath.IsPathRooted(Result) And Not inWorkDir.IsEmpty Then
    Result := TPath.GetFullPath(TPath.Combine(inWorkDir, Result));
End;

Procedure SnapshotConfig(Const inContext: TAEGitRepositoryContext;
  Const inSnapshot: TDictionary<String, String>; Const inRepository: Pgit_repository;
  Const inWorkDir: String);
Var
  config: Pgit_config;
  value: PAnsiChar;
  utf8name: UTF8String;
  configvalue: String;
  name, resolved: String;
  a, rc: Integer;
  home, xdg, gitdir, infopath: String;
Begin
  config := nil;
  rc := git_repository_config_snapshot(@config, inRepository);

  If HandleGitOutput(inContext, 'git_repository_config_snapshot', rc, [geError, geNotFound]) Then
  Try
    For a := 0 To 4 Do
    Begin
      Case a Of
        0: name := 'core.attributesFile';
        1: name := 'core.autocrlf';
        2: name := 'core.eol';
        3: name := 'core.safecrlf';
      Else
        name := 'core.ignorecase';
      End;

      utf8name := UTF8String(name);
      value := nil;
      rc := git_config_get_string(@value, config, PAnsiChar(utf8name));

      If HandleGitOutput(inContext, 'git_config_get_string', rc, [geNotFound]) And Assigned(value) Then
      Begin
        configvalue := String(UTF8String(value));
        AddPolicySnapshotEntry(inSnapshot, 'cfg:' + name, configvalue);

        If name = 'core.attributesFile' Then
        Begin
          resolved := ResolveConfigFilePath(configvalue, inWorkDir);

          If Not resolved.IsEmpty Then
            AddPolicySnapshotEntry(inSnapshot, 'ext:' + resolved.ToLower, FileFingerprint(resolved));
        End;
      End
      Else
        AddPolicySnapshotEntry(inSnapshot, 'cfg:' + name, 'M');
    End;
  Finally
    git_config_free(config);
    LogLibGit2Call(inContext, 'git_config_free');
  End;

  // git_repository_path returns the git directory; use it directly.
  value := git_repository_path(inRepository);
  LogLibGit2Call(inContext, 'git_repository_path');

  If Assigned(value) Then
    gitdir := String(UTF8String(value));

  infopath := 'M';

  If Not gitdir.IsEmpty Then
    infopath := FileFingerprint(TPath.Combine(gitdir.TrimRight(['\', '/']), 'info\attributes'));

  AddPolicySnapshotEntry(inSnapshot, 'info:attributes', infopath);

  home := GetEnvironmentVariable('USERPROFILE');
  xdg := GetEnvironmentVariable('XDG_CONFIG_HOME');

  If xdg.IsEmpty And Not home.IsEmpty Then
    xdg := TPath.Combine(home, '.config');

  If Not xdg.IsEmpty Then
    AddPolicySnapshotEntry(inSnapshot, 'global:' + TPath.Combine(xdg, 'git\attributes').ToLower,
      FileFingerprint(TPath.Combine(xdg, 'git\attributes')));

  If Not home.IsEmpty Then
    AddPolicySnapshotEntry(inSnapshot, 'global:' + TPath.Combine(home, '.gitattributes').ToLower,
      FileFingerprint(TPath.Combine(home, '.gitattributes')));
End;

Function BuildPolicySnapshot(Const inContext: TAEGitRepositoryContext;
  Const inRepository: Pgit_repository): TDictionary<String, String>;
Var
  workdir: PAnsiChar;
  workdirpath: String;
Begin
  Result := TDictionary<String, String>.Create;
  Try
    SnapshotIndexAttributes(inContext, Result, inRepository);

    workdir := git_repository_workdir(inRepository);
    LogLibGit2Call(inContext, 'git_repository_workdir');

    If Assigned(workdir) Then
    Begin
      workdirpath := String(UTF8String(workdir));
      SnapshotWorkTreeAttributes(Result, workdirpath, '');
    End
    Else
      workdirpath := '';

    SnapshotConfig(inContext, Result, inRepository, workdirpath);
  Except
    Result.Free;

    Raise;
  End;
End;

Procedure AddPolicyChangePrefix(Const inKey: String; Const inPrefixes: TStringList);
Var
  relativepath, prefix: String;
  slash: Integer;
Begin
  If inKey.StartsWith('wt:') Then
    relativepath := inKey.Substring(3)
  Else If inKey.StartsWith('idx:') Then
    relativepath := inKey.Substring(4)
  Else
  Begin
    prefix := '';

    If inPrefixes.IndexOf(prefix) < 0 Then
      inPrefixes.Add(prefix);

    Exit;
  End;

  slash := relativepath.LastIndexOf('/');

  If slash < 0 Then
    prefix := ''
  Else
    prefix := relativepath.Substring(0, slash + 1);

  If inPrefixes.IndexOf(prefix) < 0 Then
    inPrefixes.Add(prefix);
End;

Procedure ComparePolicySnapshots(Const inOld, inNew: TDictionary<String, String>; Const inPrefixes: TStringList);
Var
  pair: TPair<String, String>;
  oldvalue: String;
Begin
  For pair In inNew Do
    If (Not inOld.TryGetValue(pair.Key, oldvalue)) Or (oldvalue <> pair.Value) Then
      AddPolicyChangePrefix(pair.Key, inPrefixes);

  For pair In inOld Do
    If Not inNew.ContainsKey(pair.Key) Then
      AddPolicyChangePrefix(pair.Key, inPrefixes);
End;

Function IndexFileStamp(Const inContext: TAEGitRepositoryContext; Const inRepository: Pgit_repository): String;
Var
  gitdir: PAnsiChar;
  path: String;
Begin
  Result := '';
  gitdir := git_repository_path(inRepository);
  LogLibGit2Call(inContext, 'git_repository_path');

  If Not Assigned(gitdir) Then
    Exit;

  path := TPath.Combine(String(UTF8String(gitdir)).TrimRight(['\', '/']), 'index');

  If FileExists(path) Then
    Result := FileFingerprint(path);
End;

Procedure ZeroIndexEntryStats(Const inContext: TAEGitRepositoryContext; Const inIndex: Pgit_index;
  Const inEntry: Pgit_index_entry);
Var
  copied: git_index_entry;
Begin
  If (inEntry^.ctime.seconds = 0) And (inEntry^.ctime.nanoseconds = 0) And
    (inEntry^.mtime.seconds = 0) And (inEntry^.mtime.nanoseconds = 0) And
    (inEntry^.file_size = 0) Then
    Exit;

  copied := inEntry^;
  copied.ctime.seconds := 0;
  copied.ctime.nanoseconds := 0;
  copied.mtime.seconds := 0;
  copied.mtime.nanoseconds := 0;
  copied.file_size := 0;

  HandleGitOutput(inContext, 'git_index_add', git_index_add(inIndex, @copied));
End;

Procedure InvalidateIndexByPrefixes(Const inRepository: Pgit_repository; Const inContext: TAEGitRepositoryContext;
  Const inPrefixes: TStringList);
Var
  idx: Pgit_index;
  entry: Pgit_index_entry;
  count, a: Integer;
  stage: Cardinal;
  rc: Integer;
  path, prefix: String;
  matched: Boolean;
Begin
  If Not Assigned(inRepository) Or (inPrefixes.Count = 0) Then
    Exit;

  idx := nil;
  rc := git_repository_index(@idx, inRepository);

  If Not HandleGitOutput(inContext, 'git_repository_index', rc, [geError, geNotFound]) Or Not Assigned(idx) Then
    Exit;

  Try
    HandleGitOutput(inContext, 'git_attr_cache_flush', git_attr_cache_flush(inRepository), [geError]);

    count := Integer(git_index_entrycount(idx));
    LogLibGit2Call(inContext, 'git_index_entrycount');

    For a := count - 1 DownTo 0 Do
    Begin
      entry := git_index_get_byindex(idx, a);
      LogLibGit2Call(inContext, 'git_index_get_byindex');

      If Not Assigned(entry) Then
        Continue;

      stage := (entry^.flags And GIT_INDEX_ENTRY_STAGEMASK) Shr GIT_INDEX_ENTRY_STAGESHIFT;

      If stage <> 0 Then
        Continue;

      path := String(UTF8String(entry^.path));
      matched := False;

      For prefix In inPrefixes Do
      Begin
        If prefix.IsEmpty Then
          matched := True
        Else If (Length(path) >= Length(prefix)) And SameText(Copy(path, 1, Length(prefix)), prefix) Then
          matched := True;

        If matched Then
          Break;
      End;

      If Not matched Then
        Continue;

      ZeroIndexEntryStats(inContext, idx, entry);
    End;
  Finally
    git_index_free(idx);
    LogLibGit2Call(inContext, 'git_index_free');
  End;
End;

Procedure InvalidateIndexByPath(Const inRepository: Pgit_repository; Const inContext: TAEGitRepositoryContext;
  Const inPath: String);
Var
  idx: Pgit_index;
  entry: Pgit_index_entry;
  count, a: Integer;
  stage: Cardinal;
  rc: Integer;
  prefixes: TStringList;
Begin
  If Not Assigned(inRepository) Then
    Exit;

  If inPath.IsEmpty Then
  Begin
    prefixes := TStringList.Create;
    Try
      prefixes.Add('');
      InvalidateIndexByPrefixes(inRepository, inContext, prefixes);
    Finally
      prefixes.Free;
    End;

    Exit;
  End;

  idx := nil;
  rc := git_repository_index(@idx, inRepository);

  If Not HandleGitOutput(inContext, 'git_repository_index', rc, [geError, geNotFound]) Or Not Assigned(idx) Then
    Exit;

  Try
    count := Integer(git_index_entrycount(idx));
    LogLibGit2Call(inContext, 'git_index_entrycount');

    For a := count - 1 DownTo 0 Do
    Begin
      entry := git_index_get_byindex(idx, a);
      LogLibGit2Call(inContext, 'git_index_get_byindex');

      If Not Assigned(entry) Then
        Continue;

      stage := (entry^.flags And GIT_INDEX_ENTRY_STAGEMASK) Shr GIT_INDEX_ENTRY_STAGESHIFT;

      If stage <> 0 Then
        Continue;

      If Not SameText(String(UTF8String(entry^.path)), inPath) Then
        Continue;

      ZeroIndexEntryStats(inContext, idx, entry);
    End;
  Finally
    git_index_free(idx);
    LogLibGit2Call(inContext, 'git_index_free');
  End;
End;

Procedure SyncRepositoryEncodingPolicy(Const inRepository: Pgit_repository; Const inContext: TAEGitRepositoryContext);
Var
  key, stamp: String;
  policy: TRepositoryEncodingPolicy;
  current, oldsnapshot: TDictionary<String, String>;
  changed: TStringList;
Begin
  If Not Assigned(inRepository) Then
    Exit;

  key := RepositoryPolicyKey(inContext, inRepository);

  If key.IsEmpty Then
    Exit;

  policy := FindRepositoryPolicy(key);

  If Not Assigned(policy) Then
  Begin
    policy := TRepositoryEncodingPolicy.Create;
    policy._key := key;
    policy._snapshot.Free;
    policy._snapshot := BuildPolicySnapshot(inContext, inRepository);
    Policies.Add(policy);

    Exit;
  End;

  If policy._pendingprefixes.Count > 0 Then
  Begin
    stamp := IndexFileStamp(inContext, inRepository);

    If stamp <> policy._pendingindexstamp Then
    Begin
      policy._pendingprefixes.Clear;
      policy._pendingindexstamp := '';
    End;
  End;

  current := BuildPolicySnapshot(inContext, inRepository);
  changed := TStringList.Create;
  Try
    changed.CaseSensitive := False;
    changed.Duplicates := dupIgnore;

    ComparePolicySnapshots(policy._snapshot, current, changed);

    oldsnapshot := policy._snapshot;
    policy._snapshot := current;
    current := nil;
    oldsnapshot.Free;

    If changed.Count > 0 Then
    Begin
      For stamp In changed Do
        If policy._pendingprefixes.IndexOf(stamp) < 0 Then
          policy._pendingprefixes.Add(stamp);

      policy._pendingindexstamp := IndexFileStamp(inContext, inRepository);
    End;

    If policy._pendingprefixes.Count > 0 Then
      InvalidateIndexByPrefixes(inRepository, inContext, policy._pendingprefixes);
  Finally
    changed.Free;
    current.Free;
  End;
End;

Procedure InvalidateRepositoryEncodingStats(Const inRepository: Pgit_repository; Const inPath: String);
Var
  context: TAEGitRepositoryContext;
  prefixes: TStringList;
Begin
  If Not Assigned(inRepository) Then
    Exit;

  context := FindWorkTreeEncodingContext(inRepository);

  If inPath.IsEmpty Then
  Begin
    prefixes := TStringList.Create;
    Try
      prefixes.Add('');
      InvalidateIndexByPrefixes(inRepository, context, prefixes);
    Finally
      prefixes.Free;
    End;
  End
  Else
    InvalidateIndexByPath(inRepository, context, inPath);
End;

Procedure RegisterWorkTreeEncodingContext(Const inRepository: Pgit_repository; Const inContext: TAEGitRepositoryContext);
Var
  item: TEncodingContext;
  i: Integer;
Begin
  If Not Assigned(inRepository) Or Not Assigned(inContext) Then
    Exit;

  OverrideLock.Acquire;
  Try
    For i := Contexts.Count - 1 DownTo 0 Do
      If Contexts[i].repository = inRepository Then
        Contexts.Delete(i);

    item := TEncodingContext.Create;

    item.repository := inRepository;
    item.context := inContext;

    Contexts.Add(item);

    EncodingFilterContext := inContext;

    If Not FilterRegistered Then
      RegisterWorkTreeEncodingFilter(inContext);
  Finally
    OverrideLock.Release;
  End;

  SyncRepositoryEncodingPolicy(inRepository, inContext);
End;

Procedure UnregisterWorkTreeEncodingContext(Const inRepository: Pgit_repository);
Var
  context: TAEGitRepositoryContext;
  i: Integer;
Begin
  If Not Assigned(inRepository) Then
    Exit;

  context := nil;

  OverrideLock.Acquire;
  Try
    For i := Contexts.Count - 1 DownTo 0 Do
      If Contexts[i].repository = inRepository Then
      Begin
        context := Contexts[i].context;

        Contexts.Delete(i);
      End;

    If EncodingFilterContext = context Then
    Begin
      If Contexts.Count > 0 Then
        EncodingFilterContext := Contexts[0].context
      Else
        EncodingFilterContext := nil;
    End;

    If (Contexts.Count = 0) And FilterRegistered Then
      UnregisterWorkTreeEncodingFilter(context);
  Finally
    OverrideLock.Release;
  End;
End;

initialization
  Overrides := TObjectList<TEncodingOverride>.Create(True);
  Contexts := TObjectList<TEncodingContext>.Create(True);
  Policies := TObjectList<TRepositoryEncodingPolicy>.Create(True);
  OverrideLock := TCriticalSection.Create;

finalization
  If FilterRegistered Then
    UnregisterWorkTreeEncodingFilter(nil);

  OverrideLock.Free;
  Policies.Free;
  Contexts.Free;
  Overrides.Free;

End.
