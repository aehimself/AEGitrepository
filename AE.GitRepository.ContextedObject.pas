{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}

Unit AE.GitRepository.ContextedObject;

Interface

Uses AE.GitRepository.Context, libgit2, System.SysUtils;

Type
  TAEGitRepositoryContextedObject = Class
  strict private
    _context: TAEGitRepositoryContext;
    Function DecodePatch(Const inBuffer: git_buf; Const inDiff: Pgit_diff; Const inRepository: Pgit_repository; Const inEncoding: TEncoding; Const inWorkTreePatch: Boolean): String;
    Function GetDiffFileEncoding(Const inFile: git_diff_file; Const inRepository: Pgit_repository; Const inEncoding: TEncoding): TEncoding;
    Function GetPatchString(Const inDiff: Pgit_diff; Const inRepository: Pgit_repository; Const inEncoding: TEncoding; Const inWorkTreePatch: Boolean = False): String;
    Function GetWorkTreeDiffIndex: Pgit_index;
  strict protected
    Function GetBlobContent(Const inOid: Pgit_oid; Const inRepository: Pgit_repository; Const inEncoding: TEncoding = nil): String;
    Function GetFileContentFromTree(Const inTree: Pgit_tree; Const inGitPath: String; Const inRepository: Pgit_repository; Const inEncoding: TEncoding = nil): String;
    Function GetPatchBetweenTrees(Const inFromTree: Pgit_tree; Const inToTree: Pgit_tree; Const inFileNames: TArray<String>; Const inEncoding: TEncoding = nil): String;
    Function GetPatchFromCommit(Const inCommit: Pgit_commit; Const inFileNames: TArray<String>; Const inRepository: Pgit_repository; Const inEncoding: TEncoding = nil): String;
    Function GetPatchFromWorkTree(Const inFileNames: TArray<String>; Const inStagedPatch: Boolean; Const inEncoding: TEncoding = nil): String;
    Property Context: TAEGitRepositoryContext Read _context;
  public
    Constructor Create(Const inContext: TAEGitRepositoryContext); ReIntroduce; Virtual;
  End;

Implementation

Uses AE.GitRepository.TypeDef, AE.GitRepository.Encoding;

Function TAEGitRepositoryContextedObject.DecodePatch(Const inBuffer: git_buf; Const inDiff: Pgit_diff; Const inRepository: Pgit_repository; Const inEncoding: TEncoding; Const inWorkTreePatch: Boolean): String;
Var
  bytes, line: TBytes;
  start, finish, size, patchindex: NativeInt;
  inhunk, encodingsresolved: Boolean;
  oldencoding, newencoding: TEncoding;
  delta: Pgit_diff_delta;
  builder: TStringBuilder;
Begin
  size := NativeInt(inBuffer.size);
  SetLength(bytes, size);

  If size > 0 Then
    Move(inBuffer.ptr^, bytes[0], size);

  builder := TStringBuilder.Create;
  Try
    start := 0;
    patchindex := -1;
    inhunk := False;
    encodingsresolved := False;
    oldencoding := TEncoding.UTF8;
    newencoding := TEncoding.UTF8;

    While start < size Do
    Begin
      finish := start;

      While (finish < size) And (bytes[finish] <> 10) Do
        Inc(finish);

      If finish < size Then
        Inc(finish);

      SetLength(line, finish - start);
      Move(bytes[start], line[0], finish - start);

      If (Length(line) >= 11) And (CompareMem(@line[0], PAnsiChar(AnsiString('diff --git ')), 11)) Then
      Begin
        Inc(patchindex);

        inhunk := False;
        encodingsresolved := False;
      End
      Else If (Length(line) >= 3) And (CompareMem(@line[0], PAnsiChar(AnsiString('@@ ')), 3)) Then
      Begin
        If patchindex < 0 Then
          Raise EEncodingError.Create('Patch hunk has no file header');

        If Not encodingsresolved Then
        Begin
          delta := git_diff_get_delta(inDiff, patchindex);

          Context.DoLibGit2Call('git_diff_get_delta');

          If Not Assigned(delta) Then
            Raise EEncodingError.Create('Missing diff entry');

          oldencoding := GetDiffFileEncoding(delta.old_file, inRepository, inEncoding);

          If inWorkTreePatch Then
            newencoding := TEncoding.UTF8
          Else
            newencoding := GetDiffFileEncoding(delta.new_file, inRepository, inEncoding);

          encodingsresolved := True;
        End;

        inhunk := True;

        builder.Append(TEncoding.UTF8.GetString(line));

        start := finish;

        Continue;
      End;

      If inhunk And (Length(line) > 0) And (line[0] In [Ord(' '), Ord('+'), Ord('-')]) Then
      Begin
        builder.Append(Char(line[0]));

        If Length(line) > 1 Then
        Begin
          If inWorkTreePatch And (line[0] = Ord('+')) Then
          Begin
            builder.Append(DecodeGitBytes(@line[1], Length(line) - 1));

            start := finish;

            Continue;
          End
          Else If line[0] = Ord('+') Then
            builder.Append(newencoding.GetString(line, 1, Length(line) - 1))
          Else
            builder.Append(oldencoding.GetString(line, 1, Length(line) - 1));
        End;
      End
      Else
        builder.Append(TEncoding.UTF8.GetString(line));

      start := finish;
    End;

    Result := builder.ToString;
  Finally
    FreeAndNil(builder);
  End;
End;

Function TAEGitRepositoryContextedObject.GetBlobContent(Const inOid: Pgit_oid; Const inRepository: Pgit_repository; Const inEncoding: TEncoding): String;
Var
  blob: Pgit_blob;
  rawcontent: Pointer;
  rawsize: git_object_size_t;
Begin
  Result := '';

  If Not Assigned(inOid) Or (git_oid_is_zero(inOid) <> 0) Then
    Exit;

  If Not Context.HandleLibGit2Output('git_blob_lookup', git_blob_lookup(@blob, inRepository, inOid), [geNotFound]) Then
    Exit;

  Try
    If Context.HandleLibGit2Bool('git_blob_is_binary', git_blob_is_binary(blob)) Then
      Exit;

    rawcontent := git_blob_rawcontent(blob);

    Context.DoLibGit2Call('git_blob_rawcontent');

    rawsize := git_blob_rawsize(blob);

    Context.DoLibGit2Call('git_blob_rawsize');

    Result := DecodeGitBytes(rawcontent, NativeInt(rawsize), inEncoding);
  Finally
    git_blob_free(blob);

    Context.DoLibGit2Call('git_blob_free');
  End;
End;

Function TAEGitRepositoryContextedObject.GetFileContentFromTree(Const inTree: Pgit_tree; Const inGitPath: String; Const inRepository: Pgit_repository; Const inEncoding: TEncoding): String;
Var
  entry: Pgit_tree_entry;
Begin
  Result := '';

  If Not Assigned(inTree) Then
    Exit;

  If Not Context.HandleLibGit2Output('git_tree_entry_bypath', git_tree_entry_bypath(@entry, inTree, PAnsiChar(UTF8String(inGitPath))), [geNotFound]) Then
    Exit;

  Try
    If git_tree_entry_type(entry) <> GIT_OBJECT_BLOB Then
    Begin
      Context.DoLibGit2Call('git_tree_entry_type');

      Exit;
    End;

    Context.DoLibGit2Call('git_tree_entry_type');

    Result := Self.GetBlobContent(git_tree_entry_id(entry), inRepository, inEncoding);

    Context.DoLibGit2Call('git_tree_entry_id');
  Finally
    git_tree_entry_free(entry);

    Context.DoLibGit2Call('git_tree_entry_free');
  End;
End;

Function TAEGitRepositoryContextedObject.GetDiffFileEncoding(Const inFile: git_diff_file;
  Const inRepository: Pgit_repository; Const inEncoding: TEncoding): TEncoding;
Var
  blob: Pgit_blob;
  rawcontent: Pointer;
  rawsize: git_object_size_t;
Begin
  Result := inEncoding;

  If Not Assigned(Result) Then
    Result := TEncoding.UTF8;

  // Added/deleted files and submodule gitlinks have a null object id; there is
  // no blob to inspect for them.
  If Context.HandleLibGit2Bool('git_oid_is_zero', git_oid_is_zero(@inFile.id)) Then
    Exit;

  If inFile.mode = GIT_FILEMODE_COMMIT Then
    Exit;

  Context.HandleLibGit2Output('git_blob_lookup', git_blob_lookup(@blob, inRepository, @inFile.id));
  Try
    rawcontent := git_blob_rawcontent(blob);

    Context.DoLibGit2Call('git_blob_rawcontent');

    rawsize := git_blob_rawsize(blob);

    Context.DoLibGit2Call('git_blob_rawsize');

    Result := GetGitBytesEncoding(rawcontent, NativeInt(rawsize), inEncoding);
  Finally
    git_blob_free(blob);

    Context.DoLibGit2Call('git_blob_free');
  End;
End;

Function TAEGitRepositoryContextedObject.GetPatchString(Const inDiff: Pgit_diff; Const inRepository: Pgit_repository; Const inEncoding: TEncoding; Const inWorkTreePatch: Boolean): String;
Var
  buf: git_buf;
Begin
  FillChar(buf, SizeOf(buf), 0);

  Context.HandleLibGit2Output('git_diff_to_buf', git_diff_to_buf(@buf, inDiff, GIT_DIFF_FORMAT_PATCH));
  Try
    Result := DecodePatch(buf, inDiff, inRepository, inEncoding, inWorkTreePatch);
  Finally
    git_buf_dispose(@buf);

    Context.DoLibGit2Call('git_buf_dispose');
  End;
End;

Function TAEGitRepositoryContextedObject.GetPatchFromCommit(Const inCommit: Pgit_commit; Const inFileNames: TArray<String>; Const inRepository: Pgit_repository; Const inEncoding: TEncoding): String;
Var
  parent: Pgit_commit;
  tree, parenttree: Pgit_tree;
  parentcount: Cardinal;
  diff: Pgit_diff;
  options: git_diff_options;
  utffilenames: TArray<UTF8String>;
  filenames: TArray<PAnsiChar>;
  a: Integer;
Begin
  Result := '';

  If Not Assigned(inCommit) Then
    Exit;

  Context.HandleLibGit2Output('git_diff_options_init', git_diff_options_init(@options, GIT_DIFF_OPTIONS_VERSION));

  SetLength(utffilenames, Length(inFileNames));
  SetLength(filenames, Length(inFileNames));

  For a := Low(inFileNames) To High(inFileNames) Do
  Begin
    utffilenames[a] := UTF8String(inFileNames[a]);
    filenames[a] := PAnsiChar(utffilenames[a]);
  End;

  If Length(filenames) > 0 Then
  Begin
    options.pathspec.count := Length(filenames);
    options.pathspec.strings := @filenames[0];
  End;

  Context.HandleLibGit2Output('git_commit_tree', git_commit_tree(@tree, inCommit));
  Try
    parentcount := git_commit_parentcount(inCommit);
    Context.DoLibGit2Call('git_commit_parentcount');

    parent := nil;
    parenttree := nil;

    If parentcount > 0 Then
    Begin
      Context.HandleLibGit2Output('git_commit_parent', git_commit_parent(@parent, inCommit, 0));

      Context.HandleLibGit2Output('git_commit_tree', git_commit_tree(@parenttree, parent));
    End;

    Try
      Context.HandleLibGit2Output('git_diff_tree_to_tree', git_diff_tree_to_tree(@diff, inRepository, parenttree, tree, @options));
      Try
        Result := GetPatchString(diff, inRepository, inEncoding);
      Finally
        git_diff_free(diff);

        Context.DoLibGit2Call('git_diff_free');
      End;
    Finally
      If Assigned(parenttree) Then
      Begin
        git_tree_free(parenttree);

        Context.DoLibGit2Call('git_tree_free');
      End;

      If Assigned(parent) Then
      Begin
        git_commit_free(parent);

        Context.DoLibGit2Call('git_commit_free');
      End;
    End;
  Finally
    git_tree_free(tree);

    Context.DoLibGit2Call('git_tree_free');
  End;
End;

Function TAEGitRepositoryContextedObject.GetWorkTreeDiffIndex: Pgit_index;
Var
  index, filteredindex: Pgit_index;
  entry: Pgit_index_entry;
  copied: git_index_entry;
  count, a: NativeUInt;
  stage: Cardinal;
Begin
  index := nil;

  Context.HandleLibGit2Output('git_repository_index', git_repository_index(@index, Context.Repository));

  If Not Assigned(index) Then
  Begin
    Result := nil;

    Exit;
  End;

  If Not Context.HandleLibGit2Bool('git_index_has_conflicts', git_index_has_conflicts(index)) Then
  Begin
    Result := index;

    Exit;
  End;

  filteredindex := nil;

  Try
    Context.HandleLibGit2Output('git_index_new', git_index_new(@filteredindex));

    Try
      count := git_index_entrycount(index);

      Context.DoLibGit2Call('git_index_entrycount');

      For a := 0 To count - 1 Do
      Begin
        entry := git_index_get_byindex(index, a);

        Context.DoLibGit2Call('git_index_get_byindex');

        If Not Assigned(entry) Then
          Continue;

        stage := (entry^.flags And GIT_INDEX_ENTRY_STAGEMASK) Shr GIT_INDEX_ENTRY_STAGESHIFT;

        If stage = 0 Then
          Context.HandleLibGit2Output('git_index_add', git_index_add(filteredindex, entry))
        Else If stage = 2 Then
        Begin
          copied := entry^;

          GIT_INDEX_ENTRY_STAGE_SET(copied, 0);

          Context.HandleLibGit2Output('git_index_add', git_index_add(filteredindex, @copied));
        End;
      End;
    Except
      If Assigned(filteredindex) Then
      Begin
        git_index_free(filteredindex);

        Context.DoLibGit2Call('git_index_free');
      End;

      Raise;
    End;
  Finally
    git_index_free(index);

    Context.DoLibGit2Call('git_index_free');
  End;

  Result := filteredindex;
End;

Function TAEGitRepositoryContextedObject.GetPatchFromWorkTree(Const inFileNames: TArray<String>; Const inStagedPatch: Boolean; Const inEncoding: TEncoding): String;
Var
  diff: Pgit_diff;
  head: Pgit_object;
  tree: Pgit_tree;
  worktreeindex: Pgit_index;
  options: git_diff_options;
  utffilenames: TArray<UTF8String>;
  filenames: TArray<PAnsiChar>;
  a: Integer;
Begin
  Context.HandleLibGit2Output('git_diff_options_init', git_diff_options_init(@options, GIT_DIFF_OPTIONS_VERSION));

  options.flags := GIT_DIFF_INCLUDE_UNTRACKED Or GIT_DIFF_RECURSE_UNTRACKED_DIRS Or GIT_DIFF_SHOW_UNTRACKED_CONTENT;

  SetLength(utffilenames, Length(inFileNames));
  SetLength(filenames, Length(inFileNames));

  For a := Low(inFileNames) To High(inFileNames) Do
  Begin
    utffilenames[a] := UTF8String(inFileNames[a]);
    filenames[a] := PAnsiChar(utffilenames[a]);
  End;

  If Length(filenames) > 0 Then
  Begin
    options.pathspec.count := Length(filenames);
    options.pathspec.strings := @filenames[0];
  End;

  If inStagedPatch Then
  Begin
    Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@head, Context.Repository, 'HEAD'));
    Try
      Context.HandleLibGit2Output('git_commit_tree', git_commit_tree(@tree, Pgit_commit(head)));
      Try
        Context.HandleLibGit2Output('git_diff_tree_to_index', git_diff_tree_to_index(@diff, Context.Repository, tree, nil, @options));
      Finally
        git_tree_free(tree);

        Context.DoLibGit2Call('git_tree_free');
      End;
    Finally
      git_object_free(head);

      Context.DoLibGit2Call('git_object_free');
    End;
  End
  Else
  Begin
    worktreeindex := Self.GetWorkTreeDiffIndex;
    Try
      Context.HandleLibGit2Output('git_diff_index_to_workdir', git_diff_index_to_workdir(@diff, Context.Repository, worktreeindex, @options));
    Finally
      If Assigned(worktreeindex) Then
      Begin
        git_index_free(worktreeindex);

        Context.DoLibGit2Call('git_index_free');
      End;
    End;
  End;

  Try
    Result := GetPatchString(diff, Context.Repository, inEncoding, Not inStagedPatch);
  Finally
    git_diff_free(diff);

    Context.DoLibGit2Call('git_diff_free');
  End;
End;

Function TAEGitRepositoryContextedObject.GetPatchBetweenTrees(Const inFromTree: Pgit_tree; Const inToTree: Pgit_tree; Const inFileNames: TArray<String>; Const inEncoding: TEncoding): String;
Var
  diff: Pgit_diff;
  options: git_diff_options;
  utffilenames: TArray<UTF8String>;
  filenames: TArray<PAnsiChar>;
  a: NativeInt;
Begin
  Result := '';

  Context.HandleLibGit2Output('git_diff_options_init', git_diff_options_init(@options, GIT_DIFF_OPTIONS_VERSION));

  SetLength(utffilenames, Length(inFileNames));
  SetLength(filenames, Length(inFileNames));

  For a := Low(inFileNames) To High(inFileNames) Do
  Begin
    utffilenames[a] := UTF8String(inFileNames[a]);
    filenames[a] := PAnsiChar(utffilenames[a]);
  End;

  options.pathspec.count := 0;
  options.pathspec.strings := nil;

  If Length(filenames) > 0 Then
  Begin
    options.pathspec.count := Length(filenames);
    options.pathspec.strings := @filenames[0];
  End;

  Context.HandleLibGit2Output('git_diff_tree_to_tree', git_diff_tree_to_tree(@diff, Context.Repository, inFromTree, inToTree, @options));
  Try
    Result := GetPatchString(diff, Context.Repository, inEncoding);
  Finally
    git_diff_free(diff);

    Context.DoLibGit2Call('git_diff_free');
  End;
End;

Constructor TAEGitRepositoryContextedObject.Create(Const inContext: TAEGitRepositoryContext);
Begin
  inherited Create;

  _context := inContext;
End;

End.
