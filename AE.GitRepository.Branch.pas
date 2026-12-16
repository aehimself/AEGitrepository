{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}

Unit AE.GitRepository.Branch;

Interface

Uses AE.GitRepository.HeadTarget, AE.GitRepository.Context, AE.GitRepository.Commit, AE.GitRepository.RefreshableObject,
     System.Generics.Collections, libgit2;

Type
  TAEGitBranch = Class(TAEGitHeadTarget)
  strict private
    _commits: TAEGitCommits;
    _incomingcommits: Integer;
    _local: Boolean;
    _name: String;
    _outgoingcommits: Integer;
    Function AttributePathBaseName(Const inPath: String): String;
    Procedure DeleteCheckoutWorkFiles;
    Procedure InvalidateCheckoutIndexStats;
    Function TreesHaveAttributeChanges(Const inTarget: Pgit_object): Boolean;
  strict protected
    Procedure InternalCheckout; Override;
  public
    Constructor Create(Const inContext: TAEGitRepositoryContext; Const inBranchName: String; Const inLocal: Boolean); ReIntroduce;
    Destructor Destroy; Override;
    Procedure AbortMerge;
    Procedure AbortRebase;
    Procedure ContinueMerge(inMergeCommitMessage: String = '');
    Procedure ContinueRebase;
    Procedure Delete;
    Procedure Fetch(inRemote: String = ''; Const inDownloadTags: Boolean = False);
    Procedure Merge(Const inMergeFromBranch: String; inMergeCommitMessage: String = '');
    Procedure Push(inRemote: String = '');
    Procedure Rebase(inOnBranch: String = '');
    Procedure Revert_Last_Commit(Const inCommitCount: Integer);
    Procedure UpdateCommitCount(inRemote: String = '');
    Function ConfiguredRemoteName: String;
    Function MergeInProgress: Boolean;
    Function RebaseInProgress: Boolean;
    Property Commits: TAEGitCommits Read _commits;
    Property IncomingCommits: Integer Read _incomingcommits;
    Property Local: Boolean Read _local;
    Property Name: String Read _name;
    Property OutgoingCommits: Integer Read _outgoingcommits;
  End;

  TAEGitBranches = Class(TAEGitRepositoryRefreshableObject)
  strict private
    _branches: TObjectDictionary<String, TAEGitBranch>;
    _current: TAEGitHeadTarget;
    _currentowned: Boolean;
    _order: TList<String>;
    Procedure FreeCurrent;
    Function GetCurrent: TAEGitHeadTarget;
    Function GetBranch(Const inBranchName: String): TAEGitBranch;
    Function GetNames: TArray<String>;
  strict protected
    Procedure InternalClear; Override;
    Procedure InternalRefresh; Override;
  public
    Constructor Create(Const inContext: TAEGitRepositoryContext); Override;
    Destructor Destroy; Override;
    Procedure New(Const inBranchName: String);
    Procedure UpdateCurrent;
    Property Current: TAEGitHeadTarget Read GetCurrent;
    Property Names: TArray<String> Read GetNames;
    Property Branch[Const inBranchName: String]: TAEGitBranch Read GetBranch; Default;
  End;

Implementation

Uses System.SysUtils, System.IOUtils, AE.GitRepository.Exception, AE.GitRepository.TypeDef, AE.GitRepository.Libgit2Callbacks;

//
// TAEGitBranch
//

Procedure TAEGitBranch.AbortMerge;
Var
  head: Pgit_object;
Begin
  If Not Self.MergeInProgress Then
    Exit;

  Try
    Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@head, Context.Repository, 'HEAD'));
    Try
      Context.HandleLibGit2Output('git_reset', git_reset(Context.Repository, head, GIT_RESET_HARD, nil));

      Context.HandleLibGit2Output('git_repository_state_cleanup', git_repository_state_cleanup(Context.Repository));
    Finally
      git_object_free(head);

      Context.DoLibGit2Call('git_object_free');
    End;
  Finally
    Context.RefreshWorkTree;
  End;
End;

Constructor TAEGitBranch.Create(Const inContext: TAEGitRepositoryContext; Const inBranchName: String; Const inLocal: Boolean);
Begin
  inherited Create(inContext);

  _commits := TAEGitCommits.Create(Context, inBranchName);

  _incomingcommits := 0;
  _local := inLocal;
  _name := inBranchName;
  _outgoingcommits := 0;
End;

Destructor TAEGitBranch.Destroy;
Begin
  FreeAndNil(_commits);

  inherited;
End;

Function TAEGitBranch.AttributePathBaseName(Const inPath: String): String;
Var
  slash: Integer;
Begin
  slash := inPath.LastIndexOf('/');

  If slash < 0 Then
    Result := inPath
  Else
    Result := inPath.Substring(slash + 1);
End;

Procedure TAEGitBranch.InvalidateCheckoutIndexStats;
Var
  idx: Pgit_index;
  entry: Pgit_index_entry;
  copied: git_index_entry;
  count, a: Integer;
  stage: Cardinal;
Begin
  idx := nil;

  If Not Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository), [geError, geNotFound]) Then
    Exit;

  Try
    count := Integer(git_index_entrycount(idx));

    Context.DoLibGit2Call('git_index_entrycount');

    For a := 0 To count - 1 Do
    Begin
      entry := git_index_get_byindex(idx, a);

      Context.DoLibGit2Call('git_index_get_byindex');

      If Not Assigned(entry) Then
        Continue;

      stage := (entry^.flags And GIT_INDEX_ENTRY_STAGEMASK) Shr GIT_INDEX_ENTRY_STAGESHIFT;

      If stage <> 0 Then
        Continue;

      copied := entry^;
      copied.ctime.seconds := 0;
      copied.ctime.nanoseconds := 0;
      copied.mtime.seconds := 0;
      copied.mtime.nanoseconds := 0;
      copied.file_size := 0;

      Context.HandleLibGit2Output('git_index_add', git_index_add(idx, @copied));
    End;

    Context.HandleLibGit2Output('git_index_write', git_index_write(idx));
  Finally
    git_index_free(idx);

    Context.DoLibGit2Call('git_index_free');
  End;
End;

Procedure TAEGitBranch.DeleteCheckoutWorkFiles;
Var
  idx: Pgit_index;
  entry: Pgit_index_entry;
  count, a: Integer;
  stage: Cardinal;
  workdir, path, physical: String;
  workdirchar: PAnsiChar;
Begin
  idx := nil;

  If Not Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository), [geError, geNotFound]) Then
    Exit;

  Try
    workdirchar := git_repository_workdir(Context.Repository);

    Context.DoLibGit2Call('git_repository_workdir');

    If Not Assigned(workdirchar) Then
      Exit;

    workdir := String(UTF8String(workdirchar));
    count := Integer(git_index_entrycount(idx));

    Context.DoLibGit2Call('git_index_entrycount');

    For a := 0 To count - 1 Do
    Begin
      entry := git_index_get_byindex(idx, a);

      Context.DoLibGit2Call('git_index_get_byindex');

      If Not Assigned(entry) Then
        Continue;

      stage := (entry^.flags And GIT_INDEX_ENTRY_STAGEMASK) Shr GIT_INDEX_ENTRY_STAGESHIFT;

      If stage <> 0 Then
        Continue;

      If entry^.mode = GIT_FILEMODE_COMMIT Then
        Continue;

      path := String(UTF8String(entry^.path));

      If SameText(AttributePathBaseName(path), '.gitattributes') Then
        Continue;

      physical := TPath.Combine(workdir, path.Replace('/', '\'));

      If FileExists(physical) Then
        Try
          TFile.Delete(physical);
        Except
          // Best effort; checkout will still overwrite writable files.
        End;
    End;
  Finally
    git_index_free(idx);

    Context.DoLibGit2Call('git_index_free');
  End;
End;

Function TAEGitBranch.TreesHaveAttributeChanges(Const inTarget: Pgit_object): Boolean;
Var
  oldobject, newobject: Pgit_object;
  diff: Pgit_diff;
  count, a: Integer;
  delta: Pgit_diff_delta;
  oldpath, newpath: String;
Begin
  Result := False;
  oldobject := nil;
  newobject := nil;
  diff := nil;

  If Not Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@oldobject, Context.Repository, 'HEAD^{tree}'), [geNotFound, geUnbornBranch]) Then
    Exit;

  Try
    If Not Context.HandleLibGit2Output('git_object_peel', git_object_peel(@newobject, inTarget, GIT_OBJECT_TREE), [gePeel]) Then
      Exit;

    Try
      If Not Context.HandleLibGit2Output('git_diff_tree_to_tree', git_diff_tree_to_tree(@diff, Context.Repository, Pgit_tree(oldobject), Pgit_tree(newobject), nil), [geError, geNotFound]) Then
        Exit;

      Try
        count := Integer(git_diff_num_deltas(diff));

        Context.DoLibGit2Call('git_diff_num_deltas');

        For a := 0 To count - 1 Do
        Begin
          delta := git_diff_get_delta(diff, a);

          Context.DoLibGit2Call('git_diff_get_delta');

          If Not Assigned(delta) Then
            Continue;

          oldpath := '';
          newpath := '';

          If Assigned(delta^.old_file.path) Then
            oldpath := String(UTF8String(delta^.old_file.path));

          If Assigned(delta^.new_file.path) Then
            newpath := String(UTF8String(delta^.new_file.path));

          If SameText(AttributePathBaseName(oldpath), '.gitattributes') Or SameText(AttributePathBaseName(newpath), '.gitattributes') Then
          Begin
            Result := True;

            Break;
          End;
        End;
      Finally
        git_diff_free(diff);

        Context.DoLibGit2Call('git_diff_free');
      End;
    Finally
      git_object_free(newobject);

      Context.DoLibGit2Call('git_object_free');
    End;
  Finally
    git_object_free(oldobject);

    Context.DoLibGit2Call('git_object_free');
  End;
End;

Procedure TAEGitBranch.InternalCheckout;
Var
  options, forceoptions: git_checkout_options;
  obj: Pgit_object;
  localbranch, remotebranch: Pgit_reference;
  commit: Pgit_annotated_commit;
  remote: String;
  branchname: String;
  attributechanged: Boolean;
Begin
  branchname := _name;
  remote := '';

  // A local branch name may legitimately contain slashes ("feature/x"); only
  // remote-tracking names are split into <remote>/<branch>.
  If Not _local Then
    Context.SplitBranchName(branchname, remote);

  Context.HandleLibGit2Output('git_checkout_options_init', git_checkout_options_init(@options, GIT_CHECKOUT_OPTIONS_VERSION));

  options.checkout_strategy := GIT_CHECKOUT_SAFE;

  If Not Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@obj, Context.Repository, PAnsiChar(UTF8String('refs/heads/' + branchname))), [geNotFound]) Then
  Begin
    Context.HandleLibGit2Output('git_reference_lookup', git_reference_lookup(@remotebranch, Context.Repository, PAnsiChar(UTF8String('refs/remotes/' + remote + '/' + branchname))));
    Try
      Context.HandleLibGit2Output('git_annotated_commit_from_ref', git_annotated_commit_from_ref(@commit, Context.Repository, remotebranch));
      Try
        Context.HandleLibGit2Output('git_branch_create_from_annotated', git_branch_create_from_annotated(@localbranch, Context.Repository, PAnsiChar(UTF8String(branchname)), commit, 0));
        Try
          Context.HandleLibGit2Output('git_branch_set_upstream', git_branch_set_upstream(localbranch, PAnsiChar(UTF8String(remote + '/' + branchname))));

          Context.RefreshActualCommitCount;
        Finally
          git_reference_free(localbranch);

          Context.DoLibGit2Call('git_reference_free');
        End;
      Finally
        git_annotated_commit_free(commit);

        Context.DoLibGit2Call('git_annotated_commit_free');
      End;
    Finally
      git_reference_free(remotebranch);

      Context.DoLibGit2Call('git_reference_free');
    End;

    Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@obj, Context.Repository, PAnsiChar(UTF8String('refs/heads/' + branchname))));
  End;

  Try
    attributechanged := TreesHaveAttributeChanges(obj);

    Context.HandleLibGit2Output('git_checkout_tree', git_checkout_tree(Context.Repository, obj, @options));

    // A normal checkout does not rewrite a file whose blob OID is unchanged.
    // When the target tree changes attributes (for example a nested
    // .gitattributes overriding working-tree-encoding), those files must be
    // re-materialized through the new TO_WORKTREE filters.
    If attributechanged Then
    Begin
      Context.HandleLibGit2Output('git_attr_cache_flush', git_attr_cache_flush(Context.Repository));

      InvalidateCheckoutIndexStats;
      DeleteCheckoutWorkFiles;

      Context.HandleLibGit2Output('git_checkout_options_init', git_checkout_options_init(@forceoptions, GIT_CHECKOUT_OPTIONS_VERSION));

      forceoptions.checkout_strategy := GIT_CHECKOUT_FORCE;

      Context.HandleLibGit2Output('git_checkout_tree', git_checkout_tree(Context.Repository, obj, @forceoptions));
    End;
  Finally
    git_object_free(obj);

    Context.DoLibGit2Call('git_object_free');
  End;

  Context.HandleLibGit2Output('git_repository_set_head', git_repository_set_head(Context.Repository, PAnsiChar(UTF8String('refs/heads/' + branchname))));
End;

Procedure TAEGitBranch.Merge(Const inMergeFromBranch: String; inMergeCommitMessage: String = '');
Var
  checkoutoptions: git_checkout_options;
  headref, branchref, updatedref: Pgit_reference;
  theirhead: Pgit_annotated_commit;
  targetcommit, headcommit, theircommit: Pgit_commit;
  theirheads: Array[0..0] Of Pgit_annotated_commit;
  analysis: git_merge_analysis_t;
  preference: git_merge_preference_t;
  oid: Pgit_oid;
  idx: Pgit_index;
  treeoid, commitoid: git_oid;
  tree: Pgit_tree;
  signature: Pgit_signature;
  parentcommits: Array[0..1] Of Pgit_commit;
  samereference: Boolean;
  logcode: TAEGitErrorCode;
Begin
  Context.AssertCleanWorkTree;

  If inMergeCommitMessage.IsEmpty Then
    inMergeCommitMessage := 'Merge branch "' + inMergeFromBranch + '"';

  Try
    git_checkout_options_init(@checkoutoptions, GIT_CHECKOUT_OPTIONS_VERSION);

    Context.DoLibGit2Call('git_checkout_options_init');

    checkoutoptions.checkout_strategy := GIT_CHECKOUT_SAFE;

    Context.HandleLibGit2Output('', git_repository_head(@headref, Context.Repository));
    Try
      Context.HandleLibGit2Output('', git_branch_lookup(@branchref, Context.Repository, PAnsiChar(UTF8String(inMergeFromBranch)), GIT_BRANCH_LOCAL));
      Try
        samereference := git_reference_cmp(headref, branchref) = 0;

        If samereference Then
          logcode := geTrue
        Else
          logcode := geFalse;

        Context.DoLibGit2Call('git_reference_cmp', logcode);

        If samereference Then
          Exit;

        Context.HandleLibGit2Output('git_annotated_commit_from_ref', git_annotated_commit_from_ref(@theirhead, Context.Repository, branchref));
        Try
          theirheads[0] := theirhead;

          Context.HandleLibGit2Output('git_merge_analysis_for_ref', git_merge_analysis_for_ref(@analysis, @preference, Context.Repository, headref, @theirheads, 1));

          If analysis And GIT_MERGE_ANALYSIS_UP_TO_DATE <> 0 Then
            Exit;

          If (preference And GIT_MERGE_PREFERENCE_FASTFORWARD_ONLY <> 0) And (analysis And GIT_MERGE_ANALYSIS_FASTFORWARD = 0) Then
            Raise EAEGitException.Create('Repository required fast-forward which isn''t available!');

          // Fast-forward unless the repository explicitly requests not to
          If (analysis And GIT_MERGE_ANALYSIS_FASTFORWARD <> 0) And (preference And GIT_MERGE_PREFERENCE_NO_FASTFORWARD = 0) Then
          Begin
            oid := git_reference_target(branchref);

            Context.DoLibGit2Call('git_reference_target');

            Context.HandleLibGit2Output('git_commit_lookup', git_commit_lookup(@targetcommit, Context.Repository, oid));
            Try
              checkoutoptions.checkout_strategy := GIT_CHECKOUT_SAFE Or GIT_CHECKOUT_RECREATE_MISSING;

              Context.HandleLibGit2Output('git_checkout_tree', git_checkout_tree(Context.Repository, Pgit_object(targetcommit), @checkoutoptions));

              oid := git_commit_id(targetcommit);

              Context.DoLibGit2Call('git_commit_id');

              Context.HandleLibGit2Output('git_reference_set_target', git_reference_set_target(@updatedref, headref, oid, PAnsiChar(UTF8String('Fast-forward'))));

              git_reference_free(updatedref);

              Context.DoLibGit2Call('git_reference_free');
            Finally
              git_commit_free(targetcommit);

              Context.DoLibGit2Call('git_commit_free');
            End;
          End
          Else
          Begin
            // Three-way merge

            Context.HandleLibGit2Output('git_merge', git_merge(Context.Repository, @theirheads, 1, nil, @checkoutoptions));

            Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository));
            Try
              If Not Context.SolveConflicts Then
                Exit;

              Context.HandleLibGit2Output('git_index_write_tree', git_index_write_tree(@treeoid, idx));

              Context.HandleLibGit2Output('git_tree_lookup', git_tree_lookup(@tree, Context.Repository, @treeoid));
              Try
                oid := git_reference_target(headref);

                Context.DoLibGit2Call('git_reference_target');

                Context.HandleLibGit2Output('git_commit_lookup', git_commit_lookup(@headcommit, Context.Repository, oid));
                Try
                  oid := git_reference_target(branchref);

                  Context.DoLibGit2Call('git_reference_target');

                  Context.HandleLibGit2Output('git_commit_lookup', git_commit_lookup(@theircommit, Context.Repository, oid));
                  Try
                    Context.HandleLibGit2Output('git_signature_now', git_signature_now(@signature, PAnsiChar(UTF8String(Context.GetSettings.FullName)), PAnsiChar(UTF8String(Context.GetSettings.EMailAddress))));
                    Try
                      parentcommits[0] := headcommit;
                      parentcommits[1] := theircommit;

                      Context.HandleLibGit2Output('git_commit_create', git_commit_create(
                        @commitoid,
                        Context.Repository,
                        'HEAD',
                        signature,
                        signature,
                        nil,
                        PAnsiChar(UTF8String(inMergeCommitMessage)),
                        tree,
                        2,
                        @parentcommits));

                      Context.HandleLibGit2Output('git_repository_state_cleanup', git_repository_state_cleanup(Context.Repository));
                    Finally
                      git_signature_free(signature);

                      Context.DoLibGit2Call('git_signature_free');
                    End;
                  Finally
                    git_commit_free(theircommit);

                    Context.DoLibGit2Call('git_commit_free');
                  End;
                Finally
                  git_commit_free(headcommit);

                  Context.DoLibGit2Call('git_commit_free');
                End;
              Finally
                git_tree_free(tree);

                Context.DoLibGit2Call('git_tree_free');
              End;
            Finally
              git_index_free(idx);

              Context.DoLibGit2Call('git_index_free');
            End;
          End;

          Self.UpdateCommitCount;

          Context.RefreshSubmodules;
        Finally
          git_annotated_commit_free(theirhead);

          Context.DoLibGit2Call('git_annotated_commit_free');
        End;
      Finally
        git_reference_free(branchref);

        Context.DoLibGit2Call('git_reference_free');
      End;
    Finally
      git_reference_free(headref);

      Context.DoLibGit2Call('git_reference_free');
    End;
  Finally
    Context.RefreshWorkTree;
  End;
End;

Function TAEGitBranch.MergeInProgress: Boolean;
Var
  a: Integer;
Begin
  a := git_repository_state(Context.Repository);

  Context.DoLibGit2Call('git_repository_state');

  Result := a = GIT_REPOSITORY_STATE_MERGE;
End;

Procedure TAEGitBranch.Delete;
Var
  branch: Pgit_reference;
Begin
  If Context.GetCurrentBranchName = _name Then
    Raise EAEGitException.Create('Cannot delete the currently checked out branch.');

  Context.HandleLibGit2Output('git_branch_lookup', git_branch_lookup(@branch, Context.Repository, PAnsiChar(UTF8String(_name)), GIT_BRANCH_LOCAL));
  Try
    Context.HandleLibGit2Output('git_branch_delete', git_branch_delete(branch));
  Finally
    git_reference_free(branch);

    Context.DoLibGit2Call('git_reference_free');
  End;

  Context.RefreshBranches;
End;

Function TAEGitBranch.ConfiguredRemoteName: String;
Var
  branch, upstream: Pgit_reference;
Begin
  Result := '';

  If Not _local Then
    Exit;

  Context.HandleLibGit2Output('git_branch_lookup', git_branch_lookup(@branch, Context.Repository, PAnsiChar(UTF8String(_name)), GIT_BRANCH_LOCAL));
  Try
    If Context.HandleLibGit2Output('git_branch_upstream', git_branch_upstream(@upstream, branch), [geNotFound]) Then
    Try
      Result := String(UTF8String(git_reference_name(upstream)));

      Context.DoLibGit2Call('git_reference_name');
    Finally
      git_reference_free(upstream);

      Context.DoLibGit2Call('git_reference_free');
    End;
  Finally
    git_reference_free(branch);

    Context.DoLibGit2Call('git_reference_free');
  End;
End;

Procedure TAEGitBranch.UpdateCommitCount(inRemote: String = '');
Var
  localoid: git_oid;
  ref: Pgit_reference;
  remotename: String;
  remoteoid, walkoid: git_oid;
  ahead, behind: size_t;
  walk: Pgit_revwalk;
  refiterator: Pgit_reference_iterator;
  a, previncoming, prevoutgoing: Integer;
Begin
  previncoming := _incomingcommits;
  prevoutgoing := _outgoingcommits;

  If inRemote.IsEmpty Then
  Begin
    inRemote := Context.GetDefaultRemoteName;

    If inRemote.IsEmpty Then
    Begin
      // A local-only repository has no remote to compare against. This is a
      // normal state; do not turn commit counting into an error.
      _incomingcommits := -1;
      _outgoingcommits := 0;

      If (_incomingcommits <> previncoming) Or (_outgoingcommits <> prevoutgoing) Then
      Begin
        Context.ClearCommitDecorationCache;

        _commits.Refresh(False);
      End;

      Exit;
    End;
  End;

  Context.HandleLibGit2Output('git_reference_name_to_id', git_reference_name_to_id(@localoid, Context.Repository, PAnsiChar(UTF8String('refs/heads/' + _name))));

  remotename := Self.ConfiguredRemoteName;
  If Not remotename.IsEmpty Then
  Begin
    Context.HandleLibGit2Output('git_reference_name_to_id', git_reference_name_to_id(@remoteoid, Context.Repository, PAnsiChar(UTF8String(remotename))));

    Context.HandleLibGit2Output('git_graph_ahead_behind', git_graph_ahead_behind(@ahead, @behind, Context.Repository, @localoid, @remoteoid));

    _incomingcommits := behind;
    _outgoingcommits := ahead;
  End
  Else
  Begin
    _incomingcommits := -1;
    _outgoingcommits := 0;

    Context.HandleLibGit2Output('git_revwalk_new', git_revwalk_new(@walk, Context.Repository));
    Try
      Context.HandleLibGit2Output('git_revwalk_push', git_revwalk_push(walk, @localoid));

      Context.HandleLibGit2Output('git_reference_iterator_glob_new', git_reference_iterator_glob_new(@refiterator, Context.Repository, PAnsiChar(UTF8String('refs/remotes/' + inRemote + '/*'))));
      Try
        While Context.HandleLibGit2Output('git_reference_next', git_reference_next(@ref, refiterator), [geIterationOver]) Do
        Begin
          Try
            a := git_reference_type(ref);

            Context.DoLibGit2Call('git_reference_type');

            If a = GIT_REFERENCE_DIRECT Then
            Begin
              remoteoid := git_reference_target(ref)^;

              Context.DoLibGit2Call('git_reference_target');

              Context.HandleLibGit2Output('git_revwalk_hide', git_revwalk_hide(walk, @remoteoid));
            End;
          Finally
            git_reference_free(ref);

            Context.DoLibGit2Call('git_reference_free');
          End;
        End;
      Finally
        git_reference_iterator_free(refiterator);

        Context.DoLibGit2Call('git_reference_iterator_free');
      End;

      While Context.HandleLibGit2Output('git_revwalk_next', git_revwalk_next(@walkoid, walk), [geIterationOver]) Do
        Inc(_outgoingcommits);
    Finally
      git_revwalk_free(walk);

      Context.DoLibGit2Call('git_revwalk_free');
    End;
  End;

  // The commit list must also be refreshed when history shrinks (soft reset,
  // rebase, amend), not only when new commits appear.
  If (_incomingcommits <> previncoming) Or (_outgoingcommits <> prevoutgoing) Then
  Begin
    Context.ClearCommitDecorationCache;

    _commits.Refresh(False);
  End;
End;

Procedure TAEGitBranch.Fetch(inRemote: String = ''; Const inDownloadTags: Boolean = False);
Var
  remote: Pgit_remote;
  options: git_fetch_options;
  specs, fetchspecs: git_strarray;
  refs: TArray<PAnsiChar>;
  p: PPAnsiChar;
  a, specscount: Integer;
  hastagrefs: Boolean;
  utf8refs: TArray<UTF8String>;
Begin
  If inRemote.IsEmpty Then
  Begin
    inRemote := Context.GetDefaultRemoteName;

    If inRemote.IsEmpty Then
      Raise EAEGitException.Create('Cannot fetch: no remote is configured.');
  End;

  Context.HandleLibGit2Output('git_remote_lookup', git_remote_lookup(@remote, Context.Repository, PAnsiChar(UTF8String(inRemote))));
  Try
    Context.HandleLibGit2Output('git_fetch_options_init', git_fetch_options_init(@options, GIT_FETCH_OPTIONS_VERSION));

    options.callbacks.payload := Context;
    options.callbacks.credentials := LibGit2AuthCallback;

    If inDownloadTags Then
      options.download_tags := GIT_REMOTE_DOWNLOAD_TAGS_ALL;

    Context.HandleLibGit2Output('git_remote_get_fetch_refspecs', git_remote_get_fetch_refspecs(@specs, remote));
    Try
      hastagrefs := False;
      specscount := Integer(specs.Count);

      If inDownloadTags And (specscount > 0) Then
      Begin
        p := specs.strings;

        For a := 0 To specscount - 1 Do
        Begin
          hastagrefs := String(UTF8String(p^)).Contains('refs/tags/');

          If hastagrefs Then
            Break;

          Inc(p);
        End;
      End;

      SetLength(utf8refs, specscount + Ord(inDownloadTags And Not hastagrefs));
      SetLength(refs, Length(utf8refs));

      p := specs.strings;

      For a := 0 To specscount - 1 Do
      Begin
        utf8refs[a] := UTF8String(p^);
        refs[a] := PAnsiChar(utf8refs[a]);

        Inc(p);
      End;

      If inDownloadTags And Not hastagrefs Then
      Begin
        utf8refs[High(utf8refs)] := UTF8String('+refs/tags/*:refs/tags/*');
        refs[High(refs)] := PAnsiChar(utf8refs[High(utf8refs)]);
      End;
    Finally
      git_strarray_dispose(@specs);

      Context.DoLibGit2Call('git_strarray_dispose');
    End;

    fetchspecs.Count := Length(refs);

    If fetchspecs.Count > 0 Then
      fetchspecs.strings := @refs[0]
    Else
      fetchspecs.strings := nil;

    Context.HandleLibGit2Output('git_remote_fetch', git_remote_fetch(remote, @fetchspecs, @options, nil));
  Finally
    git_remote_free(remote);

    Context.DoLibGit2Call('git_remote_free');
  End;

  UpdateCommitCount(inRemote);

  If inDownloadTags Then
    Context.ClearCommitDecorationCache;
End;

Procedure TAEGitBranch.Push(inRemote: String = '');
Var
  options: git_push_options;
  remote: Pgit_remote;
  callbacks: git_remote_callbacks;
  utf8ref: UTF8String;
  ref: PAnsiChar;
  refarray: git_strarray;
  localref, remoteref: Pgit_reference;
Begin
  If inRemote.IsEmpty Then
  Begin
    inRemote := Context.GetDefaultRemoteName;

    If inRemote.IsEmpty Then
      Raise EAEGitException.Create('Cannot push: no remote is configured.');
  End;

  Context.HandleLibGit2Output('git_push_options_init', git_push_options_init(@options, GIT_PUSH_OPTIONS_VERSION));

  options.callbacks.payload := Context;
  options.callbacks.credentials := LibGit2AuthCallback;

  Context.HandleLibGit2Output('git_remote_init_callbacks', git_remote_init_callbacks(@callbacks, GIT_REMOTE_CALLBACKS_VERSION));

  callbacks.payload := Context;
  callbacks.credentials := LibGit2AuthCallback;

  utf8ref := UTF8String(Format('+refs/heads/%s:refs/heads/%s', [_name, _name]));
  ref := PAnsiChar(utf8ref);
  refarray.strings := @ref;
  refarray.Count := 1;

  Context.HandleLibGit2Output('git_remote_lookup', git_remote_lookup(@remote, Context.Repository, PAnsiChar(UTF8String(inRemote))));
  Try
    Context.HandleLibGit2Output('git_remote_connect', git_remote_connect(remote, GIT_DIRECTION_PUSH, @callbacks, nil, nil));
    Try
      Context.HandleLibGit2Output('git_remote_push', git_remote_push(remote, @refarray, @options));

      Context.HandleLibGit2Output('git_reference_lookup', git_reference_lookup(@localref, Context.Repository, PAnsiChar(UTF8String('refs/heads/' + _name))));
      Try
        If Context.HandleLibGit2Output('git_branch_upstream', git_branch_upstream(@remoteref, localref), [geNotFound]) Then
        Begin
          git_reference_free(remoteref);

          Context.DoLibGit2Call('git_reference_free');
        End
        Else
        Begin
          Context.HandleLibGit2Output('git_branch_set_upstream', git_branch_set_upstream(localref, PAnsiChar(UTF8String(inRemote + '/' + _name))));

          Context.ClearCommitDecorationCache;
        End;

        Self.UpdateCommitCount;
      Finally
        git_reference_free(localref);

        Context.DoLibGit2Call('git_reference_free');
      End;
    Finally
      Context.HandleLibGit2Output('git_remote_disconnect', git_remote_disconnect(remote));
    End;
  Finally
    git_remote_free(remote);

    Context.DoLibGit2Call('git_remote_free');
  End;
End;

Procedure TAEGitBranch.Rebase(inOnBranch: String = '');
Var
  branch, onto: Pgit_annotated_commit;
  head, ref: Pgit_reference;
  options: git_rebase_options;
  rebase: Pgit_rebase;
  rebaseop: Pgit_rebase_operation;
  remote: String;
  signature: Pgit_signature;
  oid: git_oid;
Begin
  Try
    remote := '';

    If inOnBranch.IsEmpty Then
    Begin
      remote := Context.GetDefaultRemoteName;

      If remote.IsEmpty Then
        Raise EAEGitException.Create('Cannot rebase: no remote is configured.');

      inOnBranch := remote + '/' + _name;
    End;

    Context.AssertCleanWorkTree;

    Context.HandleLibGit2Output('git_signature_now', git_signature_now(@signature, PAnsiChar(UTF8String(Context.GetSettings.FullName)), PAnsiChar(UTF8String(Context.GetSettings.EMailAddress))));
    Try
      Context.HandleLibGit2Output('git_rebase_options_init', git_rebase_options_init(@options, GIT_REBASE_OPTIONS_VERSION));

      Context.HandleLibGit2Output('git_repository_head', git_repository_head(@head, Context.Repository));
      Try
        Context.HandleLibGit2Output('git_annotated_commit_from_ref', git_annotated_commit_from_ref(@branch, Context.Repository, head));
        Try
          Context.HandleLibGit2Output('git_branch_lookup', git_branch_lookup(@ref, Context.Repository, PAnsiChar(UTF8String(inOnBranch)), GIT_BRANCH_ALL));
          Try
            Context.HandleLibGit2Output('git_annotated_commit_from_ref', git_annotated_commit_from_ref(@onto, Context.Repository, ref));
            Try
              Context.HandleLibGit2Output('git_rebase_init', git_rebase_init(@rebase, Context.Repository, branch, nil, onto, @options));
              Try
                Repeat
                  If Not Context.HandleLibGit2Output('git_rebase_next', git_rebase_next(@rebaseop, rebase), [geIterationOver]) Then
                    Break;

                  If Not Context.SolveConflicts Then
                    Raise EAEGitException.Create('Commit has conflicts, rebase aborted!');

                  Context.HandleLibGit2Output('git_rebase_commit', git_rebase_commit(@oid, rebase, nil, signature, nil, nil));
                Until False;

                Context.HandleLibGit2Output('git_rebase_finish', git_rebase_finish(rebase, signature));

                Self.UpdateCommitCount;

                Context.RefreshSubmodules;
              Finally
                git_rebase_free(rebase);

                Context.DoLibGit2Call('git_rebase_free');
              End;
            Finally
              git_annotated_commit_free(onto);

              Context.DoLibGit2Call('git_annotated_commit_free');
            End;
          Finally
            git_reference_free(ref);

            Context.DoLibGit2Call('git_reference_free');
          End;
        Finally
          git_annotated_commit_free(branch);

          Context.DoLibGit2Call('git_annotated_commit_free');
        End;
      Finally
        git_reference_free(head);

        Context.DoLibGit2Call('git_reference_free');
      End;
    Finally
      git_signature_free(signature);

      Context.DoLibGit2Call('git_signature_free');
    End;
  Finally
    Context.RefreshWorkTree;
  End;
End;

Procedure TAEGitBranch.Revert_Last_Commit(Const inCommitCount: Integer);
Var
  target: Pgit_object;
Begin
  If inCommitCount <= 0 Then
    Raise EAEGitException.Create('Invalid commit count (' + inCommitCount.ToString + ')');

  Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@target, Context.Repository, PAnsiChar(AnsiString('HEAD~' + inCommitCount.ToString))));
  Try
    Context.HandleLibGit2Output('git_reset', git_reset(Context.Repository, target, GIT_RESET_SOFT, nil));

    Context.RefreshSubmodules;
  Finally
    git_object_free(target);

    Context.DoLibGit2Call('git_object_free');
  End;

  Context.RefreshWorkTree;

  Self.UpdateCommitCount;
End;

Procedure TAEGitBranch.AbortRebase;
Var
  options: git_rebase_options;
  rebase: Pgit_rebase;
  signature: Pgit_signature;
Begin
  If Not Self.RebaseInProgress Then
    Raise EAEGitException.Create('Cannot abort rebase: no rebase is in progress.');

  Try
    Context.HandleLibGit2Output('git_rebase_options_init', git_rebase_options_init(@options, GIT_REBASE_OPTIONS_VERSION));

    Context.HandleLibGit2Output('git_signature_now', git_signature_now(@signature, PAnsiChar(UTF8String(Context.GetSettings.FullName)), PAnsiChar(UTF8String(Context.GetSettings.EMailAddress))));
    Try
      Context.HandleLibGit2Output('git_rebase_open', git_rebase_open(@rebase, Context.Repository, @options));
      Try
        Context.HandleLibGit2Output('git_rebase_abort', git_rebase_abort(rebase));

        Context.HandleLibGit2Output('git_rebase_finish', git_rebase_finish(rebase, signature));

        Context.RefreshSubmodules;
      Finally
        git_rebase_free(rebase);

        Context.DoLibGit2Call('git_rebase_free');
      End;
    Finally
      git_signature_free(signature);

      Context.DoLibGit2Call('git_signature_free');
    End;
  Finally
    Context.RefreshWorkTree;
  End;
End;

Procedure TAEGitBranch.ContinueMerge(inMergeCommitMessage: String = '');
Var
  idx: Pgit_index;
  tree: Pgit_tree;
  treeoid, commitoid: git_oid;
  headref, mergeheadref: Pgit_reference;
  headcommit, theircommit: Pgit_commit;
  signature: Pgit_signature;
  parents: Array[0..1] Of Pgit_commit;
  oid: Pgit_oid;
Begin
  If Not Self.MergeInProgress Then
    Raise EAEGitException.Create('Cannot continue merge: no merge is in progress.');

  If inMergeCommitMessage.IsEmpty Then
    inMergeCommitMessage := 'Merge commit';

  If Not Context.SolveConflicts Then
    Exit;

  Try
    Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository));
    Try
      Context.HandleLibGit2Output('git_index_write_tree', git_index_write_tree(@treeoid, idx));

      Context.HandleLibGit2Output('git_tree_lookup', git_tree_lookup(@tree, Context.Repository, @treeoid));
      Try
        Context.HandleLibGit2Output('git_repository_head', git_repository_head(@headref, Context.Repository));
        Try
          oid := git_reference_target(headref);

          Context.DoLibGit2Call('git_reference_target');

          Context.HandleLibGit2Output('git_commit_lookup', git_commit_lookup(@headcommit, Context.Repository, oid));
          Try
            Context.HandleLibGit2Output('git_reference_lookup', git_reference_lookup(@mergeheadref, Context.Repository, 'MERGE_HEAD'));
            Try
              oid := git_reference_target(mergeheadref);

              Context.DoLibGit2Call('git_reference_target');

              Context.HandleLibGit2Output('git_commit_lookup', git_commit_lookup(@theircommit, Context.Repository, oid));
              Try
                Context.HandleLibGit2Output('git_signature_now', git_signature_now(@signature, PAnsiChar(UTF8String(Context.GetSettings.FullName)), PAnsiChar(UTF8String(Context.GetSettings.EMailAddress))));
                Try
                  parents[0] := headcommit;
                  parents[1] := theircommit;

                  Context.HandleLibGit2Output('git_commit_create', git_commit_create(
                    @commitoid,
                    Context.Repository,
                    'HEAD',
                    signature,
                    signature,
                    nil,
                    PAnsiChar(UTF8String(inMergeCommitMessage)),
                    tree,
                    2,
                    @parents));

                  Context.HandleLibGit2Output('git_repository_state_cleanup', git_repository_state_cleanup(Context.Repository));

                  Self.UpdateCommitCount;

                  Context.RefreshSubmodules;
                Finally
                  git_signature_free(signature);

                  Context.DoLibGit2Call('git_signature_free');
                End;
              Finally
                git_commit_free(theircommit);

                Context.DoLibGit2Call('git_commit_free');
              End;
            Finally
              git_reference_free(mergeheadref);

              Context.DoLibGit2Call('git_reference_free');
            End;
          Finally
            git_commit_free(headcommit);

            Context.DoLibGit2Call('git_commit_free');
          End;
        Finally
          git_reference_free(headref);

          Context.DoLibGit2Call('git_reference_free');
        End;
      Finally
        git_tree_free(tree);

        Context.DoLibGit2Call('git_tree_free');
      End;
    Finally
      git_index_free(idx);

      Context.DoLibGit2Call('git_index_free');
    End;
  Finally
    Context.RefreshWorkTree;
  End;
End;

Procedure TAEGitBranch.ContinueRebase;
Var
  options: git_rebase_options;
  rebase: Pgit_rebase;
  signature: Pgit_signature;
  rebaseop: Pgit_rebase_operation;
  idx: Pgit_index;
  headobject: Pgit_object;
  treeoid: git_oid;
  headtreeoid: Pgit_oid;
  hasconflicts: Boolean;
  oid: git_oid;
Begin
  If Not Self.RebaseInProgress Then
    Raise EAEGitException.Create('Cannot continue rebase: no rebase is in progress.');

  Try
    Context.HandleLibGit2Output('git_rebase_options_init', git_rebase_options_init(@options, GIT_REBASE_OPTIONS_VERSION));

    Context.HandleLibGit2Output('git_rebase_open', git_rebase_open(@rebase, Context.Repository, @options));
    Try
      Context.HandleLibGit2Output('git_signature_now', git_signature_now(@signature, PAnsiChar(UTF8String(Context.GetSettings.FullName)), PAnsiChar(UTF8String(Context.GetSettings.EMailAddress))));
      Try
        // A failed Rebase call leaves the current operation applied but not
        // committed. Commit it (after resolving conflicts) before asking
        // libgit2 for the next operation.
        Context.HandleLibGit2Output('git_repository_index', git_repository_index(@idx, Context.Repository));
        Try
          hasconflicts := git_index_has_conflicts(idx) <> 0;

          If hasconflicts Then
            Context.DoLibGit2Call('git_index_has_conflicts', geTrue)
          Else
            Context.DoLibGit2Call('git_index_has_conflicts', geFalse);

          If hasconflicts Then
          Begin
            If Not Context.SolveConflicts Then
              Raise EAEGitException.Create('Commit has conflicts, rebase aborted!');

            Context.HandleLibGit2Output('git_rebase_commit', git_rebase_commit(@oid, rebase, nil, signature, nil, nil));
          End
          Else
          Begin
            // Conflicts may already have been resolved and staged manually.
            Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@headobject, Context.Repository, 'HEAD^{tree}'));
            Try
              headtreeoid := git_object_id(headobject);

              Context.DoLibGit2Call('git_object_id');

              Context.HandleLibGit2Output('git_index_write_tree', git_index_write_tree(@treeoid, idx));

              If git_oid_cmp(@treeoid, headtreeoid) <> 0 Then
              Begin
                Context.DoLibGit2Call('git_oid_cmp', geFalse);

                Context.HandleLibGit2Output('git_rebase_commit', git_rebase_commit(@oid, rebase, nil, signature, nil, nil), [geAlreadyApplied]);
              End
              Else
                Context.DoLibGit2Call('git_oid_cmp', geTrue);
            Finally
              git_object_free(headobject);

              Context.DoLibGit2Call('git_object_free');
            End;
          End;
        Finally
          git_index_free(idx);

          Context.DoLibGit2Call('git_index_free');
        End;

        Repeat
          If Not Context.HandleLibGit2Output('git_rebase_next', git_rebase_next(@rebaseop, rebase), [geIterationOver]) Then
            Break;

          If Not Context.SolveConflicts Then
            Raise EAEGitException.Create('Commit has conflicts, rebase aborted!');

          Context.HandleLibGit2Output('git_rebase_commit', git_rebase_commit(@oid, rebase, nil, signature, nil, nil));
        Until False;

        Context.HandleLibGit2Output('git_rebase_finish', git_rebase_finish(rebase, signature));

        Self.UpdateCommitCount;

        Context.RefreshSubmodules;
      Finally
        git_signature_free(signature);

        Context.DoLibGit2Call('git_signature_free');
      End;
    Finally
      git_rebase_free(rebase);

      Context.DoLibGit2Call('git_rebase_free');
    End;
  Finally
    Context.RefreshWorkTree;
  End;
End;

Function TAEGitBranch.RebaseInProgress: Boolean;
Var
  options: git_rebase_options;
  rebase: Pgit_rebase;
Begin
  Context.HandleLibGit2Output('git_rebase_options_init', git_rebase_options_init(@options, GIT_REBASE_OPTIONS_VERSION));

  Result := Context.HandleLibGit2Output('git_rebase_open', git_rebase_open(@rebase, Context.Repository, @options), [geNotFound]);

  If Result Then
  Begin
    git_rebase_free(rebase);

    Context.DoLibGit2Call('git_rebase_free');
  End;
End;

//
// TAEGitBranches
//

Procedure TAEGitBranches.InternalClear;
Begin
  inherited;

  Self.FreeCurrent;

  _branches.Clear;
End;

Constructor TAEGitBranches.Create(Const inContext: TAEGitRepositoryContext);
Begin
  inherited;

  _branches := TObjectDictionary<String, TAEGitBranch>.Create([doOwnsValues]);
  _order := TList<String>.Create;
End;

Destructor TAEGitBranches.Destroy;
Begin
  Self.FreeCurrent;

  FreeAndNil(_branches);
  FreeAndNil(_order);

  inherited;
End;

Procedure TAEGitBranches.FreeCurrent;
Begin
  If _currentowned Then
  Begin
    FreeAndNil(_current);

    _currentowned := False;
  End
  Else
    _current := nil;
End;

Procedure TAEGitBranches.New(Const inBranchName: String);
Var
  ref, branchref: Pgit_reference;
  commit: Pgit_commit;
Begin
  Context.HandleLibGit2Output('git_repository_head', git_repository_head(@ref, Context.Repository));
  Try
    Context.HandleLibGit2Output('git_commit_lookup', git_commit_lookup(@commit, Context.Repository, git_reference_target(ref)));
    Try
      Context.HandleLibGit2Output('git_branch_create', git_branch_create(@branchref, Context.Repository, PAnsiChar(UTF8String(inBranchName)), commit, Ord(False)));

      git_reference_free(branchref);

      Context.DoLibGit2Call('git_reference_free');
    Finally
      git_commit_free(commit);

      Context.DoLibGit2Call('git_commit_free');
    End;
  Finally
    git_reference_free(ref);

    Context.DoLibGit2Call('git_reference_free');
  End;

  If Self.Loaded Then
  Begin
    _branches.Add(inBranchName, TAEGitBranch.Create(Context, inBranchName, True));

    If Not _order.Contains(inBranchName) Then
      _order.Add(inBranchName);
  End;
End;

Function TAEGitBranches.GetCurrent: TAEGitHeadTarget;
Begin
  If Not Assigned(_current) Then
    Self.UpdateCurrent;

  Result := _current;
End;

Function TAEGitBranches.GetBranch(Const inBranchName: String): TAEGitBranch;
Begin
  If Not Self.Loaded Then
    Self.Refresh;

  Result := _branches[inBranchName];
End;

Function TAEGitBranches.GetNames: TArray<String>;
Begin
  If Not Self.Loaded Then
    Self.Refresh;

  Result := _order.ToArray;
End;

Procedure TAEGitBranches.InternalRefresh;
Var
  names: TList<TPair<String, Boolean>>;
  name: TPair<String, Boolean>;
  branch: TAEGitBranch;
  keystoremove: TList<String>;
  ref: Pgit_reference;
  iterator: Pgit_branch_iterator;
  branchtypeoutput: git_branch_t;
  branchname: PAnsiChar;
  key: String;
Begin
  Self.FreeCurrent;

  Self.Loaded := False;
  names := TList<TPair<String, Boolean>>.Create;
  Try
    Context.HandleLibGit2Output('git_branch_iterator_new', git_branch_iterator_new(@iterator, Context.Repository, GIT_BRANCH_ALL));
    Try
      Repeat
        If Not Context.HandleLibGit2Output('git_branch_next', git_branch_next(@ref, @branchtypeoutput, iterator), [geIterationOver]) Then
          Break;

        Try
          If Context.HandleLibGit2Output('git_branch_name', git_branch_name(@branchname, ref), [geNotFound]) Then
            names.Add(TPair<String, Boolean>.Create(String(UTF8String(branchname)), branchtypeoutput = GIT_BRANCH_LOCAL));
        Finally
          git_reference_free(ref);

          Context.DoLibGit2Call('git_reference_free');
        End;
      Until False;
    Finally
      git_branch_iterator_free(iterator);

      Context.DoLibGit2Call('git_branch_iterator_free');
    End;

    keystoremove := TList<String>.Create;
    Try
      _order.Clear;

      keystoremove.AddRange(_branches.Keys);

      For name In names Do
      Begin
        If _branches.TryGetValue(name.Key, branch) And (branch.Local <> name.Value) Then
        Begin
          _branches.Remove(name.Key);

          branch := nil;
        End;

        If Not Assigned(branch) Then
        Begin
          branch := TAEGitBranch.Create(Context, name.Key, name.Value);

          _branches.Add(name.Key, branch);
        End
        Else
          branch.Commits.Refresh(False);

        _order.Add(name.Key);

        keystoremove.Remove(name.Key);
      End;

      For key In keystoremove Do
        _branches.Remove(key);
    Finally
      FreeAndNil(keystoremove);
    End;

    Self.Loaded := True;

    UpdateCurrent;
  Finally
    FreeAndNil(names);
  End;
End;

Procedure TAEGitBranches.UpdateCurrent;
Var
  isbranch: Integer;
  oid: git_oid;
  ref: Pgit_reference;
  name: String;
  branchname: PAnsiChar;
  logcode: TAEGitErrorCode;
Begin
  Self.FreeCurrent;

  If Context.HandleLibGit2Output('git_repository_head', git_repository_head(@ref, Context.Repository), [geUnbornBranch]) Then
  Try
    isbranch := git_reference_is_branch(ref);

    If isbranch = 0 Then
      logcode := geFalse
    Else
      logcode := geTrue;

    Context.DoLibGit2Call('git_reference_is_branch', logcode);

    If isbranch <> 0 Then
    Begin
      If Context.HandleLibGit2Output('git_branch_name', git_branch_name(@branchname, ref), [geNotFound]) Then
        name := String(UTF8String(branchname))
      Else
        name := '';

      If Not Self.Loaded Then
        Self.Refresh;

      If _branches.ContainsKey(name) Then
        _current := _branches[name]
      Else
      Begin
        _current := TAEGitBranch.Create(Context, name, True);
        _currentowned := True;
      End;
    End
    Else
    Begin
      oid := git_reference_target(ref)^;

      Context.DoLibGit2Call('git_reference_target');

      _current := TAEGitCommit.Create(Context, Context.OidToString(@oid));
      _currentowned := True;
    End;
  Finally
    git_reference_free(ref);

    Context.DoLibGit2Call('git_reference_free');
  End;
End;

End.
