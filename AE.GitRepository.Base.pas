{
  AEGitRepository (©) 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}

Unit AE.GitRepository.Base;

Interface

Uses libgit2, AE.GitRepository.TypeDef, AE.GitRepository.Context, AE.GitRepository.Settings, AE.GitRepository.Branch,
     AE.GitRepository.Stash, AE.GitRepository.WorkTree, AE.GitRepository.CommitDecorationCache, AE.GitRepository.Remote, System.SysUtils;

Type
  TAEGitRepositoryBase = Class(TAEGitRepositoryContext)
  strict private
    _branches: TAEGitBranches;
    _commitdecorationcache: TAEGitCommitDecorationCache;
    _remotes: TAEGitRemotes;
    _repo: Pgit_repository;
    _settings: TAEGitRepositorySettings;
    _stashes: TAEGitStashes;
    _worktree: TAEGitWorkTree;
    Function GetConflictEncoding(Const inGitPath: String; Var outOwned: Boolean): TEncoding;
    Function GetConflictWorkTreePath(Const inGitPath: String): String;
    Procedure StageResolvedConflict(Const inIndex: Pgit_index; Const inGitPath: String);
    Function GetCommitDecorationCache: TAEGitCommitDecorationCache;
  strict protected
    Procedure ClearRepositoryObjects;
  protected
    Procedure ClearCommitDecoCache;
    Procedure DoLibGit2Call(Const inMethod: String; Const inErrorCode: TAEGitErrorCode = geOK); Virtual;
    Procedure RefreshCommitDecoCache;
    Procedure RefreshSubmodules; Virtual;
    Procedure SplitBranchName(Var outBranchName: String; Var outRemote: String);
    Function AuthCallback(outGitCredential: PPgit_credential; inURL, inUserName: PAnsiChar; inAllowedTypes: TAEGitAuthTypes): Integer;
    Function CurrentBranchName: String;
    Function HandleLibGit2Output(Const inMethod: String; Const inCommandResult: Integer; Const inAcceptableErrorCodes: TAEGitErrorCodes = []): Boolean; Overload;
    Function HandleLibGit2Output(Const inMethod: String; Const inCommandResult: Boolean): Boolean; Overload;
    Function ResolveConflictsManually(Const inFileName, inConflictedContent: String): Boolean; Virtual;
    Function SolveConflicts: Boolean;
    Procedure WriteConflictContent(Const inGitPath, inContent: String);
    Property CommitDecoCache: TAEGitCommitDecorationCache Read GetCommitDecorationCache;
    Property LibGit2Repository: Pgit_repository Read _repo Write _repo;
  public
    Constructor Create; ReIntroduce; Virtual;
    Destructor Destroy; Override;
    Property Branches: TAEGitBranches Read _branches;
    Property Remotes: TAEGitRemotes Read _remotes;
    Property Settings: TAEGitRepositorySettings Read _settings;
    Property Stashes: TAEGitStashes Read _stashes;
    Property WorkTree: TAEGitWorkTree Read _worktree;
  End;

Implementation

Uses System.IOUtils, AE.GitRepository.Exception, System.Generics.Collections, AE.GitRepository.Commit, AE.GitRepository.WorkTreeFile;

Function TAEGitRepositoryBase.HandleLibGit2Output(Const inMethod: String; Const inCommandResult: Integer; Const inAcceptableErrorCodes: TAEGitErrorCodes = []): Boolean;
Var
  err: PGit_Error;
  errorcode: TAEGitErrorCode;
  errorclass: TAEGitErrorClass;
Begin
  Case inCommandResult Of
    GIT_OK:
      errorcode := geOk;
    GIT_ERROR:
      errorcode := geError;
    GIT_ENOTFOUND:
      errorcode := geNotFound;
    GIT_EEXISTS:
      errorcode := geObjectExists;
    GIT_EAMBIGUOUS:
      errorcode := geAmbiguous;
    GIT_EBUFS:
      errorcode := geBufTooSmall;
    GIT_EUSER:
      errorcode := geUser;
    GIT_EBAREREPO:
      errorcode := geBareRepo;
    GIT_EUNBORNBRANCH:
      errorcode := geUnbornBranch;
    GIT_EUNMERGED:
      errorcode := geUnmerged;
    GIT_ENONFASTFORWARD:
      errorcode := geNonFastForward;
    GIT_EINVALIDSPEC:
      errorcode := geInvalidSpec;
    GIT_ECONFLICT:
      errorcode := geConflict;
    GIT_ELOCKED:
      errorcode := geLocked;
    GIT_EMODIFIED:
      errorcode := geModified;
    GIT_EAUTH:
      errorcode := geAuth;
    GIT_ECERTIFICATE:
      errorcode := geCertificate;
    GIT_EAPPLIED:
      errorcode := geAlreadyApplied;
    GIT_EPEEL:
      errorcode := gePeel;
    GIT_EEOF:
      errorcode := geEOF;
    GIT_EINVALID:
      errorcode := geInvalid;
    GIT_EUNCOMMITTED:
      errorcode := geUncommitted;
    GIT_EDIRECTORY:
      errorcode := geDirectory;
    GIT_EMERGECONFLICT:
      errorcode := geMergeConflict;
    GIT_PASSTHROUGH:
      errorcode := gePassthrough;
    GIT_ITEROVER:
      errorcode := geIterationOver;
    GIT_RETRY:
      errorcode := geRetry;
    GIT_EMISMATCH:
      errorcode := geHashMismatch;
    GIT_EINDEXDIRTY:
      errorcode := geIndexDirty;
    GIT_EAPPLYFAIL:
      errorcode := geApplyFailed;
    GIT_EOWNER:
      errorcode := geWrongOwner;
    GIT_TIMEOUT:
      errorcode := geTimeout;
    GIT_EUNCHANGED:
      errorcode := geUnchanged;
    GIT_ENOTSUPPORTED:
      errorcode := geNotSupported;
    GIT_EREADONLY:
      errorcode := geReadOnly;
    Else
      errorcode := geUnknown;
  End;

  DoLibGit2Call(inMethod, errorcode);

  Result := errorcode = geOK;

  If Not Result And Not (errorcode In inAcceptableErrorCodes) Then
  Begin
    err := git_error_last;

    DoLibGit2Call('git_error_last');

    Case err.klass Of
      GIT_ERROR_NONE:
        errorclass := ecNone;
      GIT_ERROR_NOMEMORY:
        errorclass := ecNoMemory;
      GIT_ERROR_OS:
        errorclass := ecOperatingSystem;
      GIT_ERROR_INVALID:
        errorclass := ecInvalid;
      GIT_ERROR_REFERENCE:
        errorclass := ecReference;
      GIT_ERROR_ZLIB:
        errorclass := ecZlib;
      GIT_ERROR_REPOSITORY:
        errorclass := ecRepository;
      GIT_ERROR_CONFIG:
        errorclass := ecConfig;
      GIT_ERROR_REGEX:
        errorclass := ecRegex;
      GIT_ERROR_ODB:
        errorclass := ecObjectDatabase;
      GIT_ERROR_INDEX:
        errorclass := ecIndex;
      GIT_ERROR_OBJECT:
        errorclass := ecObject;
      GIT_ERROR_NET:
        errorclass := ecNetwork;
      GIT_ERROR_TAG:
        errorclass := ecTag;
      GIT_ERROR_TREE:
        errorclass := ecTree;
      GIT_ERROR_INDEXER:
        errorclass := ecIndexer;
      GIT_ERROR_SSL:
        errorclass := ecSsl;
      GIT_ERROR_SUBMODULE:
        errorclass := ecSubmodule;
      GIT_ERROR_THREAD:
        errorclass := ecThread;
      GIT_ERROR_STASH:
        errorclass := ecStash;
      GIT_ERROR_CHECKOUT:
        errorclass := ecCheckout;
      GIT_ERROR_FETCHHEAD:
        errorclass := ecFetchHead;
      GIT_ERROR_MERGE:
        errorclass := ecMerge;
      GIT_ERROR_SSH:
        errorclass := ecSsh;
      GIT_ERROR_FILTER:
        errorclass := ecFilter;
      GIT_ERROR_REVERT:
        errorclass := ecRevert;
      GIT_ERROR_CALLBACK:
        errorclass := ecCallback;
      GIT_ERROR_CHERRYPICK:
        errorclass := ecCherryPick;
      GIT_ERROR_DESCRIBE:
        errorclass := ecDescribe;
      GIT_ERROR_REBASE:
        errorclass := ecRebase;
      GIT_ERROR_FILESYSTEM:
        errorclass := ecFileSystem;
      GIT_ERROR_PATCH:
        errorclass := ecPatch;
      GIT_ERROR_WORKTREE:
        errorclass := ecWorkTree;
      GIT_ERROR_SHA:
        errorclass := ecSha;
      GIT_ERROR_HTTP:
        errorclass := ecHttp;
      GIT_ERROR_INTERNAL:
        errorclass := ecInternal;
      GIT_ERROR_GRAFTS:
        errorclass := ecGrafts;
      Else
        errorclass := ecUnknown;
    End;

    Raise EAELibGitException.Create(errorcode, inMethod, errorclass, String(UTF8String(err.message)));
  End;
End;

Function TAEGitRepositoryBase.AuthCallback(outGitCredential: PPgit_credential; inURL, inUserName: PAnsiChar; inAllowedTypes: TAEGitAuthTypes): Integer;
Var
  utf8user, utf8pass, utf8pubkey, utf8privkey: UTF8String;
  sshuser, sshpass, pubkey, privkey: PAnsiChar;
Begin
  If Not _settings.UserName.IsEmpty Then
  Begin
    utf8user := UTF8String(_settings.UserName);
    sshuser := PAnsiChar(utf8user);
  End
  Else
    sshuser := inUsername;

  If Not _settings.Password.IsEmpty Then
  Begin
    utf8pass := UTF8String(_settings.Password);
    sshpass := PAnsiChar(utf8pass);
  End
  Else
    sshpass := nil;

  If (gaSshKey In inAllowedTypes) And _settings.UseSSHKeyAuth Then
  Begin
    If Not _settings.SSHPublicKey.IsEmpty Then
    Begin
      utf8pubkey := UTF8String(_settings.SSHPublicKey);
      pubkey := PAnsiChar(utf8pubkey);
    End
    Else
      pubkey := nil;

    If Not _settings.SSHPrivateKey.IsEmpty Then
    Begin
      utf8privkey := UTF8String(_settings.SSHPrivateKey);
      privkey := PAnsiChar(utf8privkey);
    End
    Else
      privkey := nil;

    Result := git_credential_ssh_key_new(outGitCredential, sshuser, pubkey, privkey, sshpass);

    DoLibGit2Call('git_credential_ssh_key_new');
  End
  Else If gaUserPassPlainText In inAllowedTypes Then
  Begin
    Result := git_credential_userpass_plaintext_new(outGitCredential, sshuser, sshpass);

    DoLibGit2Call('git_credential_userpass_plaintext_new');
  End
  Else
    Result := -1;
End;

Procedure TAEGitRepositoryBase.ClearCommitDecoCache;
Begin
  If _commitdecorationcache.Loaded Then
    _commitdecorationcache.Clear;
End;

Procedure TAEGitRepositoryBase.RefreshCommitDecoCache;
Var
  iterator: Pgit_reference_iterator;
  ref, headref: Pgit_reference;
  shortname: PAnsiChar;
  hash: String;
  oid: Pgit_oid;
  obj: Pgit_object;

  Function TryGetCommitHashFromReference(Const inRef: Pgit_reference; out outHash: String): Boolean;
  Var
    resolvedRef: Pgit_reference;
    targetRef: Pgit_reference;
  Begin
    Result := False;
    outHash := '';

    targetRef := inRef;
    resolvedRef := nil;

    // 1. Check if it's a symbolic reference (e.g., refs/remotes/origin/HEAD)
    If git_reference_type(inRef) = GIT_REFERENCE_SYMBOLIC Then
    Begin
      DoLibGit2Call('git_reference_type');

      // 2. Attempt to resolve it to a direct reference
      If git_reference_resolve(@resolvedRef, inRef) <> 0 Then
      Begin
        // The symbolic reference points to a branch that doesn't exist locally.
        // Gracefully return False instead of letting git_reference_peel crash.
        Exit(False);
      End;
      DoLibGit2Call('git_reference_resolve');
      targetRef := resolvedRef;
    End
    Else
    Begin
      DoLibGit2Call('git_reference_type');
    End;

    Try
      oid := git_reference_target(targetRef);
      DoLibGit2Call('git_reference_target');

      If Assigned(oid) Then
      Begin
        outHash := OidToString(oid);
        Result := True;
        Exit;
      End;

      // 3. Fallback to peeling (useful for tags pointing to tags, though rare for branches)
      If HandleLibGit2Output('git_reference_peel', git_reference_peel(@obj, targetRef, GIT_OBJECT_COMMIT), [gePeel]) Then
      Try
        oid := git_object_id(obj);
        DoLibGit2Call('git_object_id');

        If Assigned(oid) Then
        Begin
          outHash := OidToString(oid);
          Result := True;
        End;
      Finally
        git_object_free(obj);
        DoLibGit2Call('git_object_free');
      End;
    Finally
      // 4. Free the resolved reference if we created one
      If Assigned(resolvedRef) Then
      Begin
        git_reference_free(resolvedRef);
        DoLibGit2Call('git_reference_free');
      End;
    End;
  End;
Begin
  _commitdecorationcache.Clear;

  HandleLibGit2Output('git_reference_iterator_glob_new', git_reference_iterator_glob_new(@iterator, _repo, PAnsiChar(UTF8String('refs/tags/*'))));
  Try
    While HandleLibGit2Output('git_reference_next', git_reference_next(@ref, iterator), [geIterationOver]) Do
    Try
      HandleLibGit2Output('git_reference_peel', git_reference_peel(@obj, ref, GIT_OBJECT_COMMIT));
      Try
        oid := git_object_id(obj);

        DoLibGit2Call('git_object_id');

        hash := OidToString(oid);

        shortname := git_reference_shorthand(ref);

        DoLibGit2Call('git_reference_shorthand');

        _commitdecorationcache.AddCommitTag(hash, String(UTF8String(shortname)));
      Finally
        git_object_free(obj);

        DoLibGit2Call('git_object_free');
      End
    Finally
      git_reference_free(ref);
    End;
  Finally
    git_reference_iterator_free(iterator);

    DoLibGit2Call('git_reference_iterator_free');
  End;

  HandleLibGit2Output('git_reference_iterator_glob_new', git_reference_iterator_glob_new(@iterator, _repo, PAnsiChar(UTF8String('refs/heads/*'))));
  Try
    While HandleLibGit2Output('git_reference_next', git_reference_next(@ref, iterator), [geIterationOver]) Do
    Begin
      Try
        If TryGetCommitHashFromReference(ref, hash) Then
        Begin
          shortname := git_reference_shorthand(ref);

          DoLibGit2Call('git_reference_shorthand');

          _commitdecorationcache.AddCommitBranch(hash, String(UTF8String(shortname)));
        End;
      Finally
        git_reference_free(ref);

        DoLibGit2Call('git_reference_free');
      End;
    End;
  Finally
    git_reference_iterator_free(iterator);

    DoLibGit2Call('git_reference_iterator_free');
  End;

  HandleLibGit2Output('git_reference_iterator_glob_new', git_reference_iterator_glob_new(@iterator, _repo, PAnsiChar(UTF8String('refs/remotes/*'))));
  Try
    While HandleLibGit2Output('git_reference_next', git_reference_next(@ref, iterator), [geIterationOver]) Do
    Begin
      Try
        If TryGetCommitHashFromReference(ref, hash) Then
        Begin
          shortname := git_reference_shorthand(ref);

          DoLibGit2Call('git_reference_shorthand');

          _commitdecorationcache.AddCommitBranch(hash, String(UTF8String(shortname)));
        End;
      Finally
        git_reference_free(ref);

        DoLibGit2Call('git_reference_free');
      End;
    End;
  Finally
    git_reference_iterator_free(iterator);

    DoLibGit2Call('git_reference_iterator_free');
  End;

  If HandleLibGit2Output('git_repository_head', git_repository_head(@headref, _repo), [geUnbornBranch]) Then
  Try
    If TryGetCommitHashFromReference(headref, hash) Then
      _commitdecorationcache.Head := hash;
  Finally
    git_reference_free(headref);

    DoLibGit2Call('git_reference_free');
  End;

  _commitdecorationcache.Loaded := True;
End;

Function TAEGitRepositoryBase.ResolveConflictsManually(Const inFileName, inConflictedContent: String): Boolean;
Begin
  Result := False;
End;

Constructor TAEGitRepositoryBase.Create;
Begin
  inherited;

  _branches := TAEGitBranches.Create(Self);
  _commitdecorationcache := TAEGitCommitDecorationCache.Create;
  _remotes := TAEGitRemotes.Create(Self);
  _settings := TAEGitRepositorySettings.Create;
  _stashes := TAEGitStashes.Create(Self);
  _worktree := TAEGitWorkTree.Create(Self);

  _repo := nil;
End;

Function TAEGitRepositoryBase.CurrentBranchName: String;
Begin
  If _branches.Current Is TAEGitBranch Then
    Result := TAEGitBranch(_branches.Current).Name
  Else If _branches.Current Is TAEGitCommit Then
    Result := TAEGitCommit(_branches.Current).Hash
  Else
    Result := '';
End;

Destructor TAEGitRepositoryBase.Destroy;
Begin
  If Assigned(_repo) Then
  Begin
    git_repository_free(_repo);

    DoLibGit2Call('git_repository_free');

    _repo := nil;
  End;

  FreeAndNil(_worktree);
  FreeAndNil(_stashes);
  FreeAndNil(_settings);
  FreeAndNil(_remotes);
  FreeAndNil(_commitdecorationcache);
  FreeAndNil(_branches);

  inherited;
End;

Procedure TAEGitRepositoryBase.DoLibGit2Call(Const inMethod: String; Const inErrorCode: TAEGitErrorCode = geOK);
Begin
  // Descendants can override this method to forward low-level call logs.
End;

Function TAEGitRepositoryBase.GetCommitDecorationCache: TAEGitCommitDecorationCache;
Begin
  If Not _commitdecorationcache.Loaded Then
    RefreshCommitDecoCache;

  Result := _commitdecorationcache;
End;

Function TAEGitRepositoryBase.HandleLibGit2Output(Const inMethod: String; Const inCommandResult: Boolean): Boolean;
Var
  ec: TAEGitErrorCode;
Begin
  If inCommandResult Then
    ec := geTrue
  Else
    ec := geFalse;

  DoLibGit2Call(inMethod, ec);

  Result := inCommandResult;
End;

Procedure TAEGitRepositoryBase.RefreshSubmodules;
Begin
  // Submodule collection ownership is implemented in descendants.
End;

Procedure TAEGitRepositoryBase.ClearRepositoryObjects;
Begin
  _branches.Clear;
  _stashes.Clear;
  _worktree.Clear;
End;

Function TAEGitRepositoryBase.GetConflictEncoding(Const inGitPath: String; Var outOwned: Boolean): TEncoding;
Var
  wtfile, temporary: TAEGitWorkTreeFile;
Begin
  For wtfile In _worktree.Files(inGitPath) Do
    If Assigned(wtfile.ContentEncoding) Then
      Exit(wtfile.GetEffectiveContentEncoding(outOwned));

  temporary := TAEGitWorkTreeFile.Create(Self, inGitPath, gfsConflicted);
  Try
    Result := temporary.GetEffectiveContentEncoding(outOwned);
  Finally
    temporary.Free;
  End;
End;

Function TAEGitRepositoryBase.GetConflictWorkTreePath(Const inGitPath: String): String;
Var
  workdir: PAnsiChar;
Begin
  workdir := git_repository_workdir(_repo);
  DoLibGit2Call('git_repository_workdir');

  If Not Assigned(workdir) Then
    Raise EAEGitException.Create('The repository has no working directory!');

  Result := TPath.Combine(String(UTF8String(workdir)), inGitPath.Replace('/', '\'));
End;

Procedure TAEGitRepositoryBase.WriteConflictContent(Const inGitPath, inContent: String);
Var
  encoding: TEncoding;
  owned: Boolean;
Begin
  encoding := GetConflictEncoding(inGitPath, owned);
  Try
    TFile.WriteAllBytes(GetConflictWorkTreePath(inGitPath), encoding.GetBytes(inContent));
  Finally
    If owned Then
      encoding.Free;
  End;
End;

Procedure TAEGitRepositoryBase.StageResolvedConflict(Const inIndex: Pgit_index; Const inGitPath: String);
Var
  encoding: TEncoding;
  owned: Boolean;
  gitpath: UTF8String;
  entry: Pgit_index_entry;
  updated: git_index_entry;
  filters: Pgit_filter_list;
  filtered: git_buf;
  bytes: TBytes;
  buffer: Pointer;
  size: NativeUInt;
  empty: Byte;
Begin
  encoding := GetConflictEncoding(inGitPath, owned);
  Try
    gitpath := UTF8String(inGitPath);
    If encoding.CodePage = TEncoding.UTF8.CodePage Then
      HandleLibGit2Output('git_index_add_bypath', git_index_add_bypath(inIndex, PAnsiChar(gitpath)))
    Else
    Begin
      entry := git_index_get_bypath(inIndex, PAnsiChar(gitpath), 2);
      DoLibGit2Call('git_index_get_bypath');

      If Not Assigned(entry) Then
      Begin
        entry := git_index_get_bypath(inIndex, PAnsiChar(gitpath), 3);
        DoLibGit2Call('git_index_get_bypath');
      End;

      If Not Assigned(entry) Then
      Begin
        entry := git_index_get_bypath(inIndex, PAnsiChar(gitpath), 1);
        DoLibGit2Call('git_index_get_bypath');
      End;

      If Not Assigned(entry) Then
        Raise EAEGitException.Create('File is missing from the index: ' + inGitPath);

      FillChar(updated, SizeOf(updated), 0);
      updated.mode := entry.mode;
      updated.path := PAnsiChar(gitpath);
      bytes := TEncoding.UTF8.GetBytes(encoding.GetString(TFile.ReadAllBytes(GetConflictWorkTreePath(inGitPath))));
      empty := 0;
      buffer := @empty;
      size := Length(bytes);

      If size > 0 Then
        buffer := @bytes[0];

      filters := nil;
      HandleLibGit2Output('git_filter_list_load', git_filter_list_load(@filters, _repo, nil, PAnsiChar(gitpath), GIT_FILTER_TO_ODB, 0));
      Try
        FillChar(filtered, SizeOf(filtered), 0);
        Try
          If Assigned(filters) Then
          Begin
            HandleLibGit2Output('git_filter_list_apply_to_buffer', git_filter_list_apply_to_buffer(@filtered, filters, PAnsiChar(buffer), size));
            buffer := filtered.ptr;
            size := filtered.size;
          End;

          HandleLibGit2Output('git_index_add_from_buffer', git_index_add_from_buffer(inIndex, @updated, buffer, size));
        Finally
          git_buf_dispose(@filtered);
          DoLibGit2Call('git_buf_dispose');
        End;
      Finally
        If Assigned(filters) Then
        Begin
          git_filter_list_free(filters);
          DoLibGit2Call('git_filter_list_free');
        End;
      End;
    End;

    HandleLibGit2Output('git_index_write', git_index_write(inIndex));
  Finally
    If owned Then
      encoding.Free;
  End;
End;

Function TAEGitRepositoryBase.SolveConflicts: Boolean;
Var
  index: Pgit_index;
  iterator: Pgit_index_conflict_iterator;
  ancestor, ours, theirs, touse: Pgit_index_entry;
  mergeresult: git_merge_file_result;
  hasconflicts, resolved: Boolean;
  logcode: TAEGitErrorCode;
  gitpath, content: String;
  bytes: TBytes;
Begin
  Result := True;

  HandleLibGit2Output('git_repository_index', git_repository_index(@index, _repo));
  Try
    HandleLibGit2Output('git_index_read', git_index_read(index, 1));

    hasconflicts := git_index_has_conflicts(index) <> 0;

    If hasconflicts Then
      logcode := geTrue
    Else
      logcode := geFalse;

    DoLibGit2Call('git_index_has_conflicts', logcode);

    If Not hasconflicts Then
      Exit;

    HandleLibGit2Output('git_index_conflict_iterator_new', git_index_conflict_iterator_new(@iterator, index));
    Try
      While HandleLibGit2Output('git_index_conflict_next', git_index_conflict_next(@ancestor, @ours, @theirs, iterator), [geIterationOver]) Do
      Begin
        If Assigned(ours) Then
          touse := ours
        Else If Assigned(theirs) Then
          touse := theirs
        Else
          touse := ancestor;

        gitpath := String(UTF8String(touse^.path));
        HandleLibGit2Output('git_merge_file_from_index', git_merge_file_from_index(@mergeresult, _repo, ancestor, ours, theirs, nil));
        Try
          resolved := mergeresult.automergeable <> 0;

          SetLength(bytes, NativeInt(mergeresult.len));
          If mergeresult.len > 0 Then
            Move(mergeresult.ptr^, bytes[0], NativeInt(mergeresult.len));
          content := TEncoding.UTF8.GetString(bytes);

          If resolved Then
          Begin
            WriteConflictContent(gitpath, content);
            StageResolvedConflict(index, gitpath);
          End
          Else
          Begin
            resolved := ResolveConflictsManually(gitpath, content);
            If resolved Then
              StageResolvedConflict(index, gitpath);
          End;

          If Not resolved Then
            Result := False;
        Finally
          git_merge_file_result_free(@mergeresult);

          DoLibGit2Call('git_merge_file_result_free');
        End;
      End;
    Finally
      git_index_conflict_iterator_free(iterator);

      DoLibGit2Call('git_index_conflict_iterator_free');
    End;
  Finally
    git_index_free(index);

    DoLibGit2Call('git_index_free');
  End;
End;

Procedure TAEGitRepositoryBase.SplitBranchName(Var outBranchName: String; Var outRemote: String);
Begin
  If outBranchName.Contains('/') Then
  Begin
    outRemote := outBranchName.Substring(0, outBranchName.IndexOf('/'));

    outBranchName := outBranchName.Substring(outBranchName.IndexOf('/') + 1);
  End
  Else
    outRemote := Self.GetDefaultRemoteName;
End;

End.
