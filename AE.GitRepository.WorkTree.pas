{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}

Unit AE.GitRepository.WorkTree;

Interface

Uses AE.GitRepository.RefreshableObject, System.Generics.Collections, AE.GitRepository.TypeDef, AE.GitRepository.WorkTreeFile,
     AE.GitRepository.Context, AE.GitRepository.Diff, libgit2;

Type
  TResolvedSelection = Record
    SelectedPath: String;
    CanonicalPath: String;
    HasHeadEntry: Boolean;
    Mode: git_filemode_t;
    Oid: git_oid;
  End;

  TAEGitWorkTree = Class(TAEGitRepositoryRefreshableObject)
  strict private
    _changedfiles: TObjectList<TAEGitWorkTreeFile>;
    _patch: TAEMultipleGitDiff;
    Procedure AddHeadIndexEntry(Const inIndex: Pgit_index; Const inSelection: TResolvedSelection);
    Procedure CollectIndexMatches(Const inIndex: Pgit_index; Const inCanonicalPath: String; Const inIgnoreCase: Boolean; Out outPaths: TArray<String>);
    Function FindTreeEntry(Const inRootTree: Pgit_tree; Const inPath: String; Const inIgnoreCase: Boolean; Out outPath: String; Out outMode: git_filemode_t; Out outOid: git_oid): Boolean;
    Procedure GetChangedFiles(Const inChangedFiles: TAEGitChangedFileList);
    Function GetFileNames: TArray<String>;
    Function PathsEqual(Const inLeft, inRight: String; Const inIgnoreCase: Boolean): Boolean;
    Procedure RemoveIndexPath(Const inIndex: Pgit_index; Const inPath: String);
    Function ResetIndexForSelection(Const inIndex: Pgit_index; Const inSelection: TResolvedSelection; Const inIgnoreCase: Boolean): Boolean;
    Function ResolveHeadTree(Out outTreeObject: Pgit_object): Boolean;
    Procedure ResolveSelection(Const inIndex: Pgit_index; Const inHeadTree: Pgit_tree; Const inSelectedPath: String; Const inIgnoreCase: Boolean; Out outSelection: TResolvedSelection);
    Function SelectionContains(Const inSelections: TArray<TResolvedSelection>; Const inCanonicalPath: String; Const inIgnoreCase: Boolean): Boolean;
  strict protected
    Procedure InternalClear; Override;
    Procedure InternalRefresh; Override;
  public
    Constructor Create(Const inContext: TAEGitRepositoryContext); Override;
    Destructor Destroy; Override;
    Procedure ApplyPatch(Const inPatch: String);
    Procedure Commit(Const inCommitMessage: String);
    Procedure RevertFiles(Const inFileNames: TArray<String>);
    Procedure StageFiles(Const inFileNames: TArray<String>);
    Procedure UnstageFiles(Const inFileNames: TArray<String>);
    Function Files(Const inGitPath: String = ''): TArray<TAEGitWorkTreeFile>;
    Function GetPatch(Const inFileNames: TArray<String>; Const inStagedOnly: Boolean): TAEMultipleGitDiff;
    Property FileNames: TArray<String> Read GetFileNames;
  End;

Implementation

Uses System.SysUtils, AE.GitRepository.Exception;

Procedure TAEGitWorkTree.AddHeadIndexEntry(Const inIndex: Pgit_index; Const inSelection: TResolvedSelection);
Var
  entry: git_index_entry;
  pathutf8: UTF8String;
  pathlength: NativeInt;
Begin
  FillChar(entry, SizeOf(entry), 0);

  pathutf8 := UTF8String(inSelection.CanonicalPath);
  entry.path := PAnsiChar(pathutf8);
  entry.mode := inSelection.Mode;
  entry.id := inSelection.Oid;

  pathlength := Length(pathutf8);

  If pathlength < GIT_INDEX_ENTRY_NAMEMASK Then
    entry.flags := pathlength
  Else
    entry.flags := GIT_INDEX_ENTRY_NAMEMASK;

  Context.HandleLibGit2Output('git_index_add', git_index_add(inIndex, @entry));
End;

Procedure TAEGitWorkTree.CollectIndexMatches(Const inIndex: Pgit_index; Const inCanonicalPath: String; Const inIgnoreCase: Boolean; Out outPaths: TArray<String>);
Var
  count, a, b: Integer;
  entry: Pgit_index_entry;
  path: String;
  found: Boolean;
Begin
  outPaths := nil;
  count := Integer(git_index_entrycount(inIndex));

  Context.DoLibGit2Call('git_index_entrycount');

  For a := 0 To count - 1 Do
  Begin
    entry := git_index_get_byindex(inIndex, a);

    Context.DoLibGit2Call('git_index_get_byindex');

    If Not Assigned(entry) Then
      Continue;

    path := String(UTF8String(entry.path));

    If Not PathsEqual(path, inCanonicalPath, inIgnoreCase) Then
      Continue;

    found := False;

    For b := 0 To High(outPaths) Do
      If outPaths[b] = path Then
      Begin
        found := True;

        Break;
      End;

    If Not found Then
      outPaths := outPaths + [path];
  End;
End;

Function TAEGitWorkTree.FindTreeEntry(Const inRootTree: Pgit_tree; Const inPath: String; Const inIgnoreCase: Boolean; Out outPath: String; Out outMode: git_filemode_t; Out outOid: git_oid): Boolean;
Var
  parts: TArray<String>;
  current, sub: Pgit_tree;
  ownsCurrent: Boolean;
  entry, candidate: Pgit_tree_entry;
  nameptr: PAnsiChar;
  oidptr: Pgit_oid;
  a, b, count: Integer;
  component, name, prefix: String;
  componentutf8: UTF8String;
  entrytype: git_object_t;
Begin
  Result := False;
  outPath := '';
  current := inRootTree;
  ownsCurrent := False;
  Try
    parts := inPath.Split(['/']);
    prefix := '';

    For a := 0 To High(parts) Do
    Begin
      component := parts[a];

      If component.IsEmpty Then
        Exit;

      componentutf8 := UTF8String(component);

      entry := git_tree_entry_byname(current, PAnsiChar(componentutf8));

      Context.DoLibGit2Call('git_tree_entry_byname');

      If Not Assigned(entry) And inIgnoreCase Then
      Begin
        count := Integer(git_tree_entrycount(current));

        Context.DoLibGit2Call('git_tree_entrycount');

        For b := 0 To count - 1 Do
        Begin
          candidate := git_tree_entry_byindex(current, b);

          Context.DoLibGit2Call('git_tree_entry_byindex');

          If Assigned(candidate) Then
          Begin
            nameptr := git_tree_entry_name(candidate);

            Context.DoLibGit2Call('git_tree_entry_name');

            If Assigned(nameptr) And SameText(String(UTF8String(nameptr)), component) Then
            Begin
              entry := candidate;

              Break;
            End;
          End;
        End;
      End;

      If Not Assigned(entry) Then
        Exit;

      nameptr := git_tree_entry_name(entry);

      Context.DoLibGit2Call('git_tree_entry_name');

      name := String(UTF8String(nameptr));

      If prefix.IsEmpty Then
        prefix := name
      Else
        prefix := prefix + '/' + name;

      If a < High(parts) Then
      Begin
        entrytype := git_tree_entry_type(entry);

        Context.DoLibGit2Call('git_tree_entry_type');

        If entrytype <> GIT_OBJECT_TREE Then
          Exit;

        sub := nil;

        oidptr := git_tree_entry_id(entry);

        Context.DoLibGit2Call('git_tree_entry_id');

        If Not Context.HandleLibGit2Output('git_tree_lookup', git_tree_lookup(@sub, Context.Repository, oidptr), [geNotFound, geError]) Then
          Exit;

        If ownsCurrent Then
        Begin
          git_tree_free(current);

          Context.DoLibGit2Call('git_tree_free');
        End;

        current := sub;
        ownsCurrent := True;
      End
      Else
      Begin
        outPath := prefix;

        outMode := git_tree_entry_filemode(entry);

        Context.DoLibGit2Call('git_tree_entry_filemode');

        oidptr := git_tree_entry_id(entry);

        Context.DoLibGit2Call('git_tree_entry_id');

        outOid := oidptr^;
        Result := True;
      End;
    End;
  Finally
    If ownsCurrent Then
    Begin
      git_tree_free(current);

      Context.DoLibGit2Call('git_tree_free');
    End;
  End;
End;

Function TAEGitWorkTree.PathsEqual(Const inLeft, inRight: String; Const inIgnoreCase: Boolean): Boolean;
Begin
  If inIgnoreCase Then
    Result := SameText(inLeft, inRight)
  Else
    Result := inLeft = inRight;
End;

Procedure TAEGitWorkTree.RemoveIndexPath(Const inIndex: Pgit_index; Const inPath: String);
Var
  pathutf8: UTF8String;
  rc: Integer;
  a: Integer;
Begin
  pathutf8 := UTF8String(inPath);

  rc := git_index_conflict_remove(inIndex, PAnsiChar(pathutf8));

  Context.HandleLibGit2Output('git_index_conflict_remove', rc, [geNotFound]);

  For a := 0 To 3 Do
  Begin
    rc := git_index_remove(inIndex, PAnsiChar(pathutf8), a);

    Context.HandleLibGit2Output('git_index_remove', rc, [geNotFound]);
  End;
End;

Function TAEGitWorkTree.ResetIndexForSelection(Const inIndex: Pgit_index; Const inSelection: TResolvedSelection; Const inIgnoreCase: Boolean): Boolean;
Var
  paths: TArray<String>;
  path: String;
Begin
  Result := False;

  CollectIndexMatches(inIndex, inSelection.CanonicalPath, inIgnoreCase, paths);

  For path In paths Do
  Begin
    RemoveIndexPath(inIndex, path);

    Result := True;
  End;

  If inSelection.HasHeadEntry Then
  Begin
    AddHeadIndexEntry(inIndex, inSelection);

    Result := True;
  End;
End;

Function TAEGitWorkTree.ResolveHeadTree(Out outTreeObject: Pgit_object): Boolean;
Var
  unborn: Integer;
Begin
  outTreeObject := nil;
  Result := False;
  unborn := git_repository_head_unborn(Context.Repository);

  If Context.HandleLibGit2Bool('git_repository_head_unborn', unborn) Then
    Exit;

  Result := Context.HandleLibGit2Output('git_revparse_single',
    git_revparse_single(@outTreeObject, Context.Repository, 'HEAD^{tree}'), [geNotFound, geUnbornBranch]);
End;

Procedure TAEGitWorkTree.ResolveSelection(Const inIndex: Pgit_index; Const inHeadTree: Pgit_tree; Const inSelectedPath: String; Const inIgnoreCase: Boolean; Out outSelection: TResolvedSelection);
Var
  count, a: Integer;
  entry: Pgit_index_entry;
  path, foundpath: String;
  foundmode: git_filemode_t;
  foundoid: git_oid;
Begin
  outSelection.SelectedPath := inSelectedPath;
  outSelection.CanonicalPath := inSelectedPath;
  outSelection.Mode := 0;

  FillChar(outSelection.Oid, SizeOf(outSelection.Oid), 0);

  foundpath := '';

  outSelection.HasHeadEntry := Assigned(inHeadTree) And FindTreeEntry(inHeadTree, inSelectedPath, inIgnoreCase, foundpath, foundmode, foundoid);

  If outSelection.HasHeadEntry Then
  Begin
    outSelection.CanonicalPath := foundpath;
    outSelection.Mode := foundmode;
    outSelection.Oid := foundoid;

    Exit;
  End;

  count := Integer(git_index_entrycount(inIndex));

  Context.DoLibGit2Call('git_index_entrycount');

  For a := 0 To count - 1 Do
  Begin
    entry := git_index_get_byindex(inIndex, a);

    Context.DoLibGit2Call('git_index_get_byindex');

    If Not Assigned(entry) Then
      Continue;

    path := String(UTF8String(entry.path));

    If PathsEqual(path, inSelectedPath, inIgnoreCase) Then
    Begin
      outSelection.CanonicalPath := path;

      Break;
    End;
  End;
End;

Function TAEGitWorkTree.SelectionContains(Const inSelections: TArray<TResolvedSelection>; Const inCanonicalPath: String; Const inIgnoreCase: Boolean): Boolean;
Var
  selection: TResolvedSelection;
Begin
  Result := False;

  For selection In inSelections Do
    If PathsEqual(selection.CanonicalPath, inCanonicalPath, inIgnoreCase) Then
    Begin
      Result := True;

      Exit;
    End;
End;

Constructor TAEGitWorkTree.Create(Const inContext: TAEGitRepositoryContext);
Begin
  inherited;

  _changedfiles := TObjectList<TAEGitWorkTreeFile>.Create;
  _patch := TAEMultipleGitDiff.Create;
End;

Destructor TAEGitWorkTree.Destroy;
Begin
  FreeAndNil(_changedfiles);
  FreeAndNil(_patch);

  inherited;
End;

Procedure TAEGitWorkTree.InternalClear;
Begin
  inherited;

  _changedfiles.Clear;
End;

Procedure TAEGitWorkTree.Commit(Const inCommitMessage: String);
Var
  idx: Pgit_index;
  tree: Pgit_tree;
  treeoid, parentoid, commitoid: git_oid;
  parentcommit: Pgit_commit;
  parents: PPgit_commit;
  parentsarray: Array[0..0] Of Pgit_commit;
  signature: Pgit_signature;
  parentcount: Integer;
Begin
  Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository));
  Try
    Context.HandleLibGit2Output('git_index_write_tree', git_index_write_tree(@treeoid, idx));
  Finally
    git_index_free(idx);

    Context.DoLibGit2Call('git_index_free');
  End;

  Context.HandleLibGit2Output('git_tree_lookup', git_tree_lookup(@tree, Context.Repository, @treeoid));
  Try
    parentcount := 0;
    parents := nil;
    parentcommit := nil;
    Try
      If Context.HandleLibGit2Output('git_reference_name_to_id', git_reference_name_to_id(@parentoid, Context.Repository, 'HEAD'), [geNotFound, geUnbornBranch]) And
        Context.HandleLibGit2Output('git_commit_lookup', git_commit_lookup(@parentcommit, Context.Repository, @parentoid), [geNotFound]) Then
      Begin
        parentsarray[0] := parentcommit;
        parents := @parentsarray[0];
        parentcount := 1;
      End;

      Context.HandleLibGit2Output('git_signature_now', git_signature_now(@signature, PAnsiChar(UTF8String(Context.GetSettings.FullName)), PAnsiChar(UTF8String(Context.GetSettings.EMailAddress))));
      Try
        Context.HandleLibGit2Output('git_commit_create',
          git_commit_create(
            @commitoid,
            Context.Repository,
            'HEAD',
            signature,
            signature,
            nil,
            PAnsiChar(UTF8String(inCommitMessage)),
            tree,
            parentcount,
            parents
          )
        );
      Finally
        git_signature_free(signature);

        Context.DoLibGit2Call('git_signature_free');
      End;
    Finally
      If Assigned(parentcommit) Then
      Begin
        git_commit_free(parentcommit);

        Context.DoLibGit2Call('git_commit_free');
      End;
    End;
  Finally
    git_tree_free(tree);

    Context.DoLibGit2Call('git_tree_free');
  End;

  Self.Refresh(False);

  Context.RefreshCurrentBranchCommits;
End;

Procedure TAEGitWorkTree.GetChangedFiles(Const inChangedFiles: TAEGitChangedFileList);
Begin
  Context.CollectChangedFiles(inChangedFiles, True);
End;

Function TAEGitWorkTree.GetFileNames: TArray<String>;
Var
  names: TList<String>;
  wtfile: TAEGitWorkTreeFile;
Begin
  If Not Self.Loaded Then
    Self.Refresh;

  names := TList<String>.Create;
  Try
    For wtfile In _changedfiles Do
      If Not names.Contains(wtfile.GitPath) Then
        names.Add(wtfile.GitPath);

    Result := names.ToArray;
  Finally
    FreeAndNil(names);
  End;

  TArray.Sort<String>(Result);
End;

Function TAEGitWorkTree.Files(Const inGitPath: String = ''): TArray<TAEGitWorkTreeFile>;
Var
  results: TList<TAEGitWorkTreeFile>;
  wtfile: TAEGitWorkTreeFile;
Begin
  If Not Self.Loaded Then
    Self.Refresh;

  results := TList<TAEGitWorkTreeFile>.Create;
  Try
    For wtfile In _changedfiles Do
      If inGitPath.IsEmpty Or (wtfile.GitPath = inGitPath) Then
        results.Add(wtfile);

    Result := results.ToArray;
  Finally
    FreeAndNil(results);
  End;
End;

Procedure TAEGitWorkTree.ApplyPatch(Const inPatch: String);
Var
  diff: Pgit_diff;
  options: git_apply_options;
  buf: PAnsiChar;
  utf8patch: UTF8String;
Begin
  Context.HandleLibGit2Output('git_apply_options_init', git_apply_options_init(@options, GIT_APPLY_OPTIONS_VERSION));

  utf8patch := UTF8String(inPatch);
  buf := PAnsiChar(utf8patch);

  Context.HandleLibGit2Output('git_diff_from_buffer', git_diff_from_buffer(@diff, buf, Length(buf)));
  Try
    Context.HandleLibGit2Output('git_apply', git_apply(Context.Repository, diff, GIT_APPLY_LOCATION_WORKDIR, @options));
  Finally
    git_diff_free(diff);

    Context.DoLibGit2Call('git_diff_free');
  End;

  Context.RefreshWorkTree;
End;

Function TAEGitWorkTree.GetPatch(Const inFileNames: TArray<String>; Const inStagedOnly: Boolean): TAEMultipleGitDiff;
Var
  cfile: TAEGitWorkTreeFile;
Begin
  _patch.AsString := Self.GetPatchFromWorkTree(inFileNames, inStagedOnly);
  _patch.FullContents.Clear;

  For cfile In Self.Files Do
    If ((cfile.Status In AEGITSTAGEDFILESTATUSES) = inStagedOnly) And ((Length(inFileNames) = 0) Or TArray.Contains<String>(inFileNames, cfile.GitPath)) Then
      _patch.FullContents.AddOrSetValue(cfile.GitPath, cfile.OriginalContent);

  Result := _patch;
End;

Procedure TAEGitWorkTree.InternalRefresh;
Var
  changedfiles: TAEGitChangedFileList;
  toremove: TList<TAEGitWorkTreeFile>;
  pair: TPair<String, TAEGitFileStatus>;
  existing: TAEGitWorkTreeFile;
  found: Boolean;
Begin
  Self.Loaded := False;

  changedfiles := TAEGitChangedFileList.Create;
  Try
    toremove := TList<TAEGitWorkTreeFile>.Create;
    Try
      GetChangedFiles(changedfiles);

      toremove.AddRange(_changedfiles);

      For pair In changedfiles Do
      Begin
        found := False;

        For existing In toremove Do
          If (existing.GitPath = pair.Key) And (existing.Status = pair.Value) Then
          Begin
            toremove.Remove(existing);

            found := True;

            Break;
          End;

        If Not found Then
          _changedfiles.Add(TAEGitWorkTreeFile.Create(Context, pair.Key, pair.Value));
      End;

      For existing In toremove Do
        _changedfiles.Remove(existing);
    Finally
      FreeAndNil(toremove);
    End;
  Finally
    FreeAndNil(changedfiles);
  End;

  Self.Loaded := True;
End;

Procedure TAEGitWorkTree.RevertFiles(Const inFileNames: TArray<String>);
Var
  options: git_checkout_options;
  filenames: TArray<PAnsiChar>;
  utffilenames: TArray<UTF8String>;
  idx: Pgit_index;
  headobject: Pgit_object;
  headtree: Pgit_tree;
  ignorecase, changed: Boolean;
  selections: TArray<TResolvedSelection>;
  selection: TResolvedSelection;
  checkoutpaths: TArray<String>;
  pathutf8: UTF8String;
  a: NativeInt;
Begin
  idx := nil;
  headobject := nil;
  changed := False;
  selections := nil;
  checkoutpaths := nil;

  Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository));
  Try
    ResolveHeadTree(headobject);

    If Assigned(headobject) Then
      headtree := Pgit_tree(headobject)
    Else
    Begin
      // Preserve the existing contract: reverting requires a HEAD commit.
      Context.HandleLibGit2Output('git_checkout_options_init', git_checkout_options_init(@options, GIT_CHECKOUT_OPTIONS_VERSION));

      options.checkout_strategy := GIT_CHECKOUT_FORCE Or GIT_CHECKOUT_REMOVE_UNTRACKED Or GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH;
      options.paths.count := 0;
      options.paths.strings := nil;

      Context.HandleLibGit2Output('git_checkout_tree', git_checkout_tree(Context.Repository, nil, @options));

      Exit;
    End;

    ignorecase := (git_index_caps(idx) And GIT_INDEX_CAPABILITY_IGNORE_CASE) <> 0;

    Context.DoLibGit2Call('git_index_caps');

    If Length(inFileNames) = 0 Then
    Begin
      Context.HandleLibGit2Output('git_index_read_tree', git_index_read_tree(idx, headtree));

      Context.HandleLibGit2Output('git_index_write', git_index_write(idx));
    End
    Else
    Begin
      For a := Low(inFileNames) To High(inFileNames) Do
      Begin
        ResolveSelection(idx, headtree, inFileNames[a], ignorecase, selection);

        If SelectionContains(selections, selection.CanonicalPath, ignorecase) Then
          Continue;

        selections := selections + [selection];
        checkoutpaths := checkoutpaths + [selection.CanonicalPath];

        If ResetIndexForSelection(idx, selection, ignorecase) Then
          changed := True;
      End;

      If changed Then
        Context.HandleLibGit2Output('git_index_write', git_index_write(idx));
    End;
  Finally
    If Assigned(idx) Then
    Begin
      git_index_free(idx);

      Context.DoLibGit2Call('git_index_free');
    End;

    If Assigned(headobject) Then
    Begin
      git_object_free(headobject);

      Context.DoLibGit2Call('git_object_free');
    End;
  End;

  Context.HandleLibGit2Output('git_checkout_options_init', git_checkout_options_init(@options, GIT_CHECKOUT_OPTIONS_VERSION));

  options.checkout_strategy := GIT_CHECKOUT_FORCE Or GIT_CHECKOUT_REMOVE_UNTRACKED Or GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH;
  options.paths.count := 0;
  options.paths.strings := nil;

  SetLength(filenames, Length(checkoutpaths));
  SetLength(utffilenames, Length(checkoutpaths));

  For a := Low(checkoutpaths) To High(checkoutpaths) Do
  Begin
    pathutf8 := UTF8String(checkoutpaths[a]);
    utffilenames[a] := pathutf8;
    filenames[a] := PAnsiChar(utffilenames[a]);
  End;

  If length(checkoutpaths) > 0 Then
  Begin
    options.paths.count := Length(checkoutpaths);
    options.paths.strings := @filenames[0];
  End;

  // Selected index entries were restored from HEAD above. Checkout from HEAD
  // then materializes those bytes through TO_WORKTREE filters without running
  // TO_ODB filters over the restored files. Do not re-add them with
  // git_index_add_bypath: that would normalize legacy blobs into the index and
  // create an encoding-only staged change.
  Context.HandleLibGit2Output('git_checkout_tree', git_checkout_tree(Context.Repository, nil, @options));

  Self.Refresh(False);

  Context.RefreshCurrentBranchCommits;
End;

Procedure TAEGitWorkTree.StageFiles(Const inFileNames: TArray<String>);
Var
  idx: Pgit_index;
  filename: String;
  wtfile: TAEGitWorkTreeFile;
  deleted: Boolean;
Begin
  Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository));
  Try
    For filename In inFileNames Do
    Begin
      deleted := False;

      For wtfile In Self.Files(filename) Do
        If wtfile.Status = gfsDeleted Then
        Begin
          deleted := True;

          Break;
        End;

      If deleted Then
        Context.HandleLibGit2Output('git_index_remove_bypath', git_index_remove_bypath(idx, PAnsiChar(UTF8String(filename))))
      Else
        Context.HandleLibGit2Output('git_index_add_bypath', git_index_add_bypath(idx, PAnsiChar(UTF8String(filename))));
    End;

    Context.HandleLibGit2Output('git_index_write', git_index_write(idx));

    Self.Refresh(False);
  Finally
    git_index_free(idx);

    Context.DoLibGit2Call('git_index_free');
  End;
End;

Procedure TAEGitWorkTree.UnstageFiles(Const inFileNames: TArray<String>);
Var
  idx: Pgit_index;
  headobject: Pgit_object;
  headtree: Pgit_tree;
  ignorecase, changed: Boolean;
  selections: TArray<TResolvedSelection>;
  selection: TResolvedSelection;
  a: NativeInt;
Begin
  idx := nil;
  headobject := nil;
  headtree := nil;
  changed := False;
  selections := nil;

  Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository));
  Try
    ResolveHeadTree(headobject);

    If Assigned(headobject) Then
      headtree := Pgit_tree(headobject);

    ignorecase := (git_index_caps(idx) And GIT_INDEX_CAPABILITY_IGNORE_CASE) <> 0;

    Context.DoLibGit2Call('git_index_caps');

    If Length(inFileNames) = 0 Then
    Begin
      If Assigned(headtree) Then
        Context.HandleLibGit2Output('git_index_read_tree', git_index_read_tree(idx, headtree))
      Else
        Context.HandleLibGit2Output('git_index_clear', git_index_clear(idx));

      Context.HandleLibGit2Output('git_index_write', git_index_write(idx));
    End
    Else
    Begin
      For a := Low(inFileNames) To High(inFileNames) Do
      Begin
        ResolveSelection(idx, headtree, inFileNames[a], ignorecase, selection);

        If SelectionContains(selections, selection.CanonicalPath, ignorecase) Then
          Continue;

        selections := selections + [selection];

        If ResetIndexForSelection(idx, selection, ignorecase) Then
          changed := True;
      End;

      If changed Then
        Context.HandleLibGit2Output('git_index_write', git_index_write(idx));
    End;
  Finally
    If Assigned(idx) Then
    Begin
      git_index_free(idx);

      Context.DoLibGit2Call('git_index_free');
    End;

    If Assigned(headobject) Then
    Begin
      git_object_free(headobject);

      Context.DoLibGit2Call('git_object_free');
    End;
  End;

  Context.RefreshWorkTree;
End;

End.
