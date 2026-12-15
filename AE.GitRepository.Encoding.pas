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

Uses System.Classes, System.Generics.Collections, System.SyncObjs;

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
  OverrideLock: TCriticalSection;

Procedure LogLibGit2Call(Const inContext: TAEGitRepositoryContext; Const inMethod: String);
Begin
  If Assigned(inContext) Then
    inContext.DoLibGit2Call(inMethod);
End;

Function HandleGitOutput(Const inContext: TAEGitRepositoryContext; Const inMethod: String; Const inCommandResult: Integer): Boolean;
Begin
  If Assigned(inContext) Then
  Begin
    Result := inContext.HandleLibGit2Output(inMethod, inCommandResult);

    Exit;
  End;

  Result := inCommandResult >= 0;

  If Not Result Then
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

Function FindEncodingOverride(Const inRepository: Pgit_repository; Const inPath: String): Integer;
Var
  i: Integer;
Begin
  Result := -1;

  If Not Assigned(inRepository) Then
    Exit;

  For i := 0 To Overrides.Count - 1 Do
    If (Overrides[i].repository = inRepository) And (Overrides[i].path = inPath) Then
      Exit(i);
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

  OverrideLock.Acquire;
  Try
    changed := False;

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
      payload.bloboverride := Assigned(blobencoding);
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

Function MatchesIndexedContent(Const inPayload: PFilterPayload; Const inBytes: TBytes; Out outBytes: TBytes): Boolean;
Var
  index: Pgit_index;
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

  HandleGitOutput(inPayload.context, 'git_repository_index', git_repository_index(@index, inPayload.repository));
  Try
    entry := git_index_get_bypath(index, PAnsiChar(UTF8String(inPayload.path)), 0);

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
    git_index_free(index);

    LogLibGit2Call(inPayload.context, 'git_index_free');
  End;
End;

Function ConvertContent(Const inPayload: PFilterPayload; Const inBytes: TBytes): TBytes;
Var
  sourceencoding: TEncoding;
  bytes: TBytes;
  text: String;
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

    Result := bytes;
  End
  Else
  Begin
    // Blob bytes -> text -> work tree bytes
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

Function IsNonUtf8WorkTreeEncoding(Const inName: String): Boolean;
Var
  normalized: String;
Begin
  normalized := inName.Replace('-', '').Replace('_', '');

  Result := Not SameText(normalized, 'UTF8');
End;

Procedure InvalidateEncodingStats(Const inRepository: Pgit_repository; Const inContext: TAEGitRepositoryContext);
Var
  index: Pgit_index;
  entry: Pgit_index_entry;
  copied: git_index_entry;
  value: PAnsiChar;
  count, a: NativeUInt;
  stage: Cardinal;
  result: Integer;
Begin
  If Not Assigned(inRepository) Then
    Exit;

  index := nil;

  result := git_repository_index(@index, inRepository);

  LogLibGit2Call(inContext, 'git_repository_index');

  If (result <> 0) Or Not Assigned(index) Then
    Exit;

  Try
    git_attr_cache_flush(inRepository);

    LogLibGit2Call(inContext, 'git_attr_cache_flush');

    count := git_index_entrycount(index);

    LogLibGit2Call(inContext, 'git_index_entrycount');

    For a := count DownTo 1 Do
    Begin
      entry := git_index_get_byindex(index, a - 1);

      LogLibGit2Call(inContext, 'git_index_get_byindex');

      If Not Assigned(entry) Then
        Continue;

      stage := (entry^.flags And GIT_INDEX_ENTRY_STAGEMASK) Shr GIT_INDEX_ENTRY_STAGESHIFT;

      If stage <> 0 Then
        Continue;

      value := nil;

      result := git_attr_get(@value, inRepository, GIT_ATTR_CHECK_FILE_THEN_INDEX, entry^.path, 'working-tree-encoding');
      
      LogLibGit2Call(inContext, 'git_attr_get');

      If result <> 0 Then
        Continue;

      If Not HandleGitBool(inContext, 'git_attr_has_value', git_attr_has_value(value)) Then
        Continue;

      If Not IsNonUtf8WorkTreeEncoding(String(UTF8String(value))) Then
        Continue;

      copied := entry^;
      copied.ctime.seconds := 0;
      copied.ctime.nanoseconds := 0;
      copied.mtime.seconds := 0;
      copied.mtime.nanoseconds := 0;
      copied.file_size := 0;

      HandleGitOutput(inContext, 'git_index_add', git_index_add(index, @copied));
    End;
  Finally
    git_index_free(index);
    LogLibGit2Call(inContext, 'git_index_free');
  End;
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

  InvalidateEncodingStats(inRepository, inContext);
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
  OverrideLock := TCriticalSection.Create;

finalization
  If FilterRegistered Then
    UnregisterWorkTreeEncodingFilter(nil);

  OverrideLock.Free;
  Contexts.Free;
  Overrides.Free;

End.
