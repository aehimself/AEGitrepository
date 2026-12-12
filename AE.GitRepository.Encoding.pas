{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}
Unit AE.GitRepository.Encoding;

Interface

Uses libgit2, System.SysUtils;

Procedure RegisterWorkTreeEncodingFilter;
Procedure UnregisterWorkTreeEncodingFilter;
Procedure SetWorkTreeEncodingOverride(Const inOwner: TObject; Const inRepository: Pgit_repository;
  Const inPath: String; Const inEncoding: TEncoding);
Procedure ClearWorkTreeEncodingOverrides(Const inRepository: Pgit_repository);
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
    encoding: TEncoding;
    repository: Pgit_repository;
    path: String;
    mode: Integer;
    utf16bom: Boolean;
    overrideencoding: Boolean;
  End;

  TEncodingOverride = Class
    owner: TObject;
    repository: Pgit_repository;
    workdir: String;
    path: String;
    codepage: Cardinal;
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
  Overrides: TObjectList<TEncodingOverride>;
  OverrideLock: TCriticalSection;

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

Function IsLegacyUTF8BOM(Const inBytes: TBytes; Const inEncoding: TEncoding): Boolean;
Var
  text: String;
  encoded: TBytes;
Begin
  Result := False;

  If (Length(inBytes) < 3) Or (inBytes[0] <> $EF) Or (inBytes[1] <> $BB) Or (inBytes[2] <> $BF) Then
    Exit;

  If Not TryDecodeBytes(inBytes, TEncoding.UTF8, text) Then
    Exit;
  Try
    encoded := inEncoding.GetBytes(text);

    Result := inEncoding.GetString(encoded) <> text;
  Except
    On E: EEncodingError Do
      Result := True;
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

Function FilterError(Const inMessage: String): Integer;
Begin
  git_error_set_str(GIT_ERROR_FILTER, PAnsiChar(UTF8String(inMessage)));

  Result := -1;
End;

Procedure ClearWorkTreeEncodingOverrides(Const inRepository: Pgit_repository);
Var
  i: Integer;
Begin
  If Not Assigned(inRepository) Then
    Exit;

  OverrideLock.Acquire;
  Try
    For i := Overrides.Count - 1 DownTo 0 Do
      If Overrides[i].repository = inRepository Then
        Overrides.Delete(i);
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

Procedure SetWorkTreeEncodingOverride(Const inOwner: TObject; Const inRepository: Pgit_repository;
  Const inPath: String; Const inEncoding: TEncoding);
Var
  item: TEncodingOverride;
  i: Integer;
Begin
  OverrideLock.Acquire;
  Try
    For i := Overrides.Count - 1 DownTo 0 Do
      If Overrides[i].owner = inOwner Then
        Overrides.Delete(i);

    If Assigned(inEncoding) Then
    Begin
      item := TEncodingOverride.Create;

      item.owner := inOwner;
      item.repository := inRepository;

      If Assigned(inRepository) Then
        item.workdir := String(UTF8String(git_repository_workdir(inRepository)));

      item.path := inPath;
      item.codepage := inEncoding.CodePage;

      Overrides.Add(item);
    End;
  Finally
    OverrideLock.Release;
  End;
End;

Function FilterCheck(inFilter: PEncodingFilter; outPayload: PPointer; inSource: Pointer; inValues: PPAnsiChar): Integer; Cdecl;
Var
  payload: PFilterPayload;
  value: PAnsiChar;
  repository: Pgit_repository;
  name, path, normalized, workdir: String;
  codepage: Cardinal;
  i: Integer;
  found: Boolean;
Begin
  Result := GIT_PASSTHROUGH;
  Try
    path := String(UTF8String(git_filter_source_path(inSource)));
    repository := git_filter_source_repo(inSource);
    workdir := '';

    If Assigned(repository) Then
      workdir := String(UTF8String(git_repository_workdir(repository)));

    found := False;
    codepage := 0;

    OverrideLock.Acquire;
    Try
      For i := Overrides.Count - 1 DownTo 0 Do
        If Not workdir.IsEmpty And SameFileName(Overrides[i].workdir, workdir) And (Overrides[i].path = path) Then
        Begin
          codepage := Overrides[i].codepage;
          found := True;

          Break;
        End;
    Finally
      OverrideLock.Release;
    End;

    If Assigned(inValues) Then
      value := inValues^
    Else
      value := nil;

    If Not found Then
    Begin
      If Not git_attr_has_value(value) Then
        Exit;

      name := String(UTF8String(value));
    End;

    New(payload);

    payload.encoding := nil;
    payload.utf16bom := False;
    Try
      payload.path := path;
      payload.repository := repository;
      payload.mode := git_filter_source_mode(inSource);
      payload.overrideencoding := found;

      If found Then
        payload.encoding := TEncoding.GetEncoding(codepage)
      Else
      Begin
        normalized := name.Replace('-', '').Replace('_', '');
        payload.utf16bom := SameText(normalized, 'UTF16');
        payload.encoding := GetWorkTreeEncoding(name);
      End;

      outPayload^ := payload;

      Result := 0;
    Except
      payload.encoding.Free;

      Dispose(payload);

      Raise;
    End;
  Except
    On E: Exception Do
      Result := FilterError('Encoding filter for ' + path + ': ' + E.Message);
  End;
End;

Function MatchesIndexedContent(Const inPayload: PFilterPayload; Const inBytes: TBytes; Out outBytes: TBytes): Boolean;
Var
  index: Pgit_index;
  entry: Pgit_index_entry;
  blob: Pgit_blob;
  rawsize: git_object_size_t;
  i, j: Integer;
  error: Pgit_error;
  textattr, eolattr: PAnsiChar;

  Procedure CheckGitResult(Const inResult: Integer);
  Begin
    If inResult >= 0 Then
      Exit;

    error := git_error_last;

    If Assigned(error) Then
      Raise EEncodingError.Create(String(UTF8String(error.message)))
    Else
      Raise EEncodingError.Create('Unable to read indexed content');
  End;

Begin
  Result := False;

  If Not Assigned(inPayload.repository) Then
    Exit;

  CheckGitResult(git_repository_index(@index, inPayload.repository));
  Try
    entry := git_index_get_bypath(index, PAnsiChar(UTF8String(inPayload.path)), 0);

    If Not Assigned(entry) Then
      Exit;

    CheckGitResult(git_blob_lookup(@blob, inPayload.repository, @entry.id));
    Try
      rawsize := git_blob_rawsize(blob);

      If rawsize > NativeUInt(Length(inBytes)) Then
        Exit;

      SetLength(outBytes, Integer(rawsize));

      If rawsize > 0 Then
        Move(git_blob_rawcontent(blob)^, outBytes[0], Integer(rawsize));

      If EqualBytes(inBytes, outBytes) Then
      Begin
        Result := True;

        Exit;
      End;

      CheckGitResult(git_attr_get(@textattr, inPayload.repository, GIT_ATTR_CHECK_FILE_THEN_INDEX, PAnsiChar(UTF8String(inPayload.path)), 'text'));

      CheckGitResult(git_attr_get(@eolattr, inPayload.repository, GIT_ATTR_CHECK_FILE_THEN_INDEX, PAnsiChar(UTF8String(inPayload.path)), 'eol'));

      If (git_attr_value(textattr) <> GIT_ATTR_VALUE_TRUE) And ((git_attr_value(textattr) = GIT_ATTR_VALUE_FALSE) Or Not git_attr_has_value(eolattr) Or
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
    End;
  Finally
    git_index_free(index);
  End;
End;

Function ConvertContent(Const inPayload: PFilterPayload; Const inBytes: TBytes): TBytes;
Var
  encoding: TEncoding;
  bytes: TBytes;
  text: String;
  bom: Integer;
Begin
  Result := [];

  If Length(inBytes) = 0 Then
    Exit;

  encoding := inPayload.encoding;

  If Not inPayload.overrideencoding And (encoding.CodePage = TEncoding.UTF8.CodePage) Then
  Begin
    Result := Copy(inBytes);

    Exit;
  End;

  If Not inPayload.overrideencoding And IsLegacyUTF8BOM(inBytes, encoding) Then
  Begin
    Result := Copy(inBytes);

    Exit;
  End;

  bom := 0;

  If inPayload.mode = GIT_FILTER_TO_ODB Then
  Begin
    If inPayload.utf16bom Then
    Begin
      If (Length(inBytes) < 2) Or Not (((inBytes[0] = $FF) And (inBytes[1] = $FE)) Or ((inBytes[0] = $FE) And (inBytes[1] = $FF))) Then
      Begin
        If Not inPayload.overrideencoding And MatchesIndexedContent(inPayload, inBytes, Result) Then
          Exit;

        Raise EEncodingError.Create('UTF-16 content must begin with a byte order mark');
      End;

      bom := 2;

      If inBytes[0] = $FE Then
        encoding := TEncoding.BigEndianUnicode;
    End
    Else If (encoding.CodePage = 1200) Or (encoding.CodePage = 1201) Then
      If (Length(inBytes) >= 2) And (((inBytes[0] = $FF) And (inBytes[1] = $FE)) Or ((inBytes[0] = $FE) And (inBytes[1] = $FF))) Then
        Raise EEncodingError.Create('A byte order mark is not allowed for UTF-16LE or UTF-16BE');

    If Length(inBytes) = bom Then
      text := ''
    Else
      text := DecodeGitBytes(@inBytes[bom], Length(inBytes) - bom, encoding);

    Result := TEncoding.UTF8.GetBytes(text);

    If TEncoding.UTF8.GetString(Result) <> text Then
      Raise EEncodingError.Create('Input contains invalid Unicode');
  End
  Else
  Begin
    If inPayload.overrideencoding Then
      text := DecodeGitBytes(@inBytes[0], Length(inBytes), encoding)
    Else
      text := DecodeGitBytes(@inBytes[0], Length(inBytes));

    bytes := encoding.GetBytes(text);

    If encoding.GetString(bytes) <> text Then
      Raise EEncodingError.Create('Content cannot be represented in the working tree encoding');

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

      Result := FilterError('Encoding filter: ' + E.Message);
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

      Result := FilterError('Encoding filter for ' + payload.path + ': input stream failed');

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

        If Assigned(error) Then
          msg := String(UTF8String(error.message))
        Else
          msg := 'Output stream failed';

        inStream.next.close(inStream.next);

        Result := FilterError('Encoding filter for ' + payload.path + ': ' + msg);

        Exit;
      End;
    End;

    Result := inStream.next.close(inStream.next);
  Except
    On E: Exception Do
    Begin
      inStream.next.close(inStream.next);

      Result := FilterError('Encoding filter for ' + payload.path + ': ' + E.Message);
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
Begin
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
      Result := FilterError('Encoding filter: ' + E.Message);
  End;
End;

Procedure FilterCleanup(inFilter: PEncodingFilter; inPayload: Pointer); Cdecl;
Var
  payload: PFilterPayload;
Begin
  payload := PFilterPayload(inPayload);

  If Assigned(payload) Then
  Begin
    payload.encoding.Free;

    Dispose(payload);
  End;
End;

Procedure RegisterWorkTreeEncodingFilter;
Var
  error: Pgit_error;
Begin
  {$MESSAGE 'Remove the working-tree-encoding filter when libgit2 supports it natively'}

  FillChar(EncodingFilter, SizeOf(EncodingFilter), 0);

  EncodingFilter.version := 1;
  EncodingFilter.attributes := FilterAttributes;
  EncodingFilter.check := @FilterCheck;
  EncodingFilter.stream := @FilterStream;
  EncodingFilter.cleanup := @FilterCleanup;

  If git_filter_register(FilterName, @EncodingFilter, 200) < 0 Then
  Begin
    error := git_error_last;

    If Assigned(error) Then
      Raise Exception.Create('Unable to register the working-tree-encoding filter: ' + String(UTF8String(error.message)))
    Else
      Raise Exception.Create('Unable to register the working-tree-encoding filter');
  End;
End;

Procedure UnregisterWorkTreeEncodingFilter;
Var
  error: Pgit_error;
Begin
  If git_filter_unregister(FilterName) < 0 Then
  Begin
    error := git_error_last;

    If Assigned(error) Then
      Raise Exception.Create('Unable to unregister the working-tree-encoding filter: ' + String(UTF8String(error.message)))
    Else
      Raise Exception.Create('Unable to unregister the working-tree-encoding filter');
  End;
End;

initialization
  Overrides := TObjectList<TEncodingOverride>.Create(True);
  OverrideLock := TCriticalSection.Create;

finalization
  OverrideLock.Free;
  Overrides.Free;

End.
