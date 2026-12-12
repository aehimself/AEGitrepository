{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}

Unit AE.GitRepository;

Interface

Uses AE.GitRepository.TypeDef, AE.GitRepository.Base, AE.GitRepository.Submodule;

Type
  TAEGitRepository = Class(TAEGitRepositoryBase)
  strict private
    _onblockconflict: TAEGitBlockConflictCallback;
    _onlibgit2call: TAELibGit2CallLogEvent;
    _onmergeconflict: TAEGitMergeConflictCallback;
    _repodir: String;
    _submodules: TAEGitSubmodules;
    Procedure SetRepoDir(Const inRepoDir: String);
  strict protected
    Procedure CloseGitRepository;
    Procedure OpenGitRepository;
  protected
    Procedure DoLibGit2Call(Const inMethod: String; Const inErrorCode: TAEGitErrorCode = geOK); Override;
    Procedure RefreshSubmodules; Override;
    Function ResolveConflictsManually(Const inFileName, inConflictedContent: String): Boolean; Override;
  public
    Constructor Create; Override;
    Destructor Destroy; Override;
    Procedure Clone(Const inRepository: String; Const inLocalFolder: String);
    Procedure Init(Const inRepository: String; Const inIsBare: Boolean);
    Property GitRepositoryDirectory: String Read _repodir Write SetRepoDir;
    Property OnBlockConflict: TAEGitBlockConflictCallback Read _onblockconflict Write _onblockconflict;
    Property OnLibGit2Call: TAELibGit2CallLogEvent Read _onlibgit2call Write _onlibgit2call;
    Property OnMergeConflict: TAEGitMergeConflictCallback Read _onmergeconflict Write _onmergeconflict;
    Property Submodules: TAEGitSubmodules Read _submodules;
  End;

Implementation

Uses libgit2, System.SysUtils, AE.GitRepository.Exception, AE.GitRepository.Libgit2Callbacks,
     AE.GitRepository.Encoding;

Procedure TAEGitRepository.Clone(Const inRepository, inLocalFolder: String);
Var
  cloneoptions: git_clone_options;
  newrepository: Pgit_repository;
Begin
  If Assigned(LibGit2Repository) Then
    Self.CloseGitRepository;

  RegisterWorkTreeEncodingFilter(Self);

  git_clone_options_init(@cloneoptions, GIT_CLONE_OPTIONS_VERSION);

  cloneoptions.fetch_opts.callbacks.payload := Self;
  cloneoptions.fetch_opts.callbacks.credentials := LibGit2AuthCallback;

  newrepository := nil;

  HandleLibGit2Output('git_clone', git_clone(@newrepository, PAnsiChar(UTF8String(inRepository)), PAnsiChar(UTF8String(inLocalFolder)), @cloneoptions));

  LibGit2Repository := newrepository;

  _repodir := inLocalFolder;
End;

Procedure TAEGitRepository.CloseGitRepository;
Begin
  If Not Assigned(LibGit2Repository) Then
    Raise EAEGitException.Create('The repository is not yet open!');

  ClearWorkTreeEncodingOverrides(LibGit2Repository);

  git_repository_free(LibGit2Repository);

  DoLibGit2Call('git_repository_free');

  LibGit2Repository := nil;

  Self.ClearRepositoryObjects;
  _submodules.Clear;
End;

Constructor TAEGitRepository.Create;
Begin
  inherited;

  _onblockconflict := nil;
  _onlibgit2call := nil;
  _onmergeconflict := nil;
  _repodir := '';
  _submodules := TAEGitSubmodules.Create(Self);
End;

Destructor TAEGitRepository.Destroy;
Begin
  If Assigned(LibGit2Repository) Then
    Self.CloseGitRepository;

  FreeAndNil(_submodules);

  inherited;
End;

Procedure TAEGitRepository.DoLibGit2Call(Const inMethod: String; Const inErrorCode: TAEGitErrorCode = geOK);
Begin
  If Assigned(_onlibgit2call) Then
    _onlibgit2call(Self, inMethod, inErrorCode);
End;

Procedure TAEGitRepository.Init(Const inRepository: String; Const inIsBare: Boolean);
Var
  newrepository: Pgit_repository;
Begin
  If Assigned(LibGit2Repository) Then
    Self.CloseGitRepository;

  RegisterWorkTreeEncodingFilter(Self);

  newrepository := nil;

  HandleLibGit2Output('git_repository_init', git_repository_init(@newrepository, PAnsiChar(UTF8String(inRepository)), Ord(inIsBare)));

  LibGit2Repository := newrepository;

  _repodir := inRepository;
End;

Procedure TAEGitRepository.OpenGitRepository;
Var
  newrepository: Pgit_repository;
Begin
  If Assigned(LibGit2Repository) Then
    Raise EAEGitException.Create('A repository is already open!');

  RegisterWorkTreeEncodingFilter(Self);

  newrepository := nil;

  HandleLibGit2Output('git_repository_open', git_repository_open(@newrepository, PAnsiChar(UTF8String(_repodir))));

  LibGit2Repository := newrepository;
End;

Procedure TAEGitRepository.RefreshSubmodules;
Begin
  _submodules.Refresh(False);
End;

Function TAEGitRepository.ResolveConflictsManually(Const inFileName, inConflictedContent: String): Boolean;
Var
  ourindex, separatorindex, theirindex, a: NativeInt;
  ours, separator, theirs, buf, ourpart, theirpart: String;
  choice: TAEGitBlockConflictChoice;

  Procedure SkipToEOL;
  Var
    tmp: NativeInt;
  Begin
    tmp := inConflictedContent.IndexOf(#10, a);

    If tmp > -1 Then
      a := tmp + 1
    Else
      a := inConflictedContent.Length;
  End;
Begin
  Result := False;

  If Assigned(_onmergeconflict) Then
  Begin
    buf := inConflictedContent;

    _onmergeconflict(inFileName, buf, Result);

    If Result Then
      WriteConflictContent(inFileName, buf);

    Exit;
  End;

  If Not Assigned(_onblockconflict) Then
    Exit;

  ours := String.Create('<', GIT_MERGE_CONFLICT_MARKER_SIZE);
  separator := String.Create('=', GIT_MERGE_CONFLICT_MARKER_SIZE);
  theirs := String.Create('>', GIT_MERGE_CONFLICT_MARKER_SIZE);

  buf := '';
  theirindex := 0;

  Repeat
    a := theirindex;

    ourindex := inConflictedContent.IndexOf(ours, theirindex);
    separatorindex := -1;
    theirindex := -1;

    If ourindex >= 0 Then
      separatorindex := inConflictedContent.IndexOf(separator, ourindex);
    If separatorindex >= 0 Then
      theirindex := inConflictedContent.IndexOf(theirs, separatorindex);

    If (ourindex = -1) Or (separatorindex = -1) Or (theirindex = -1) Then
    Begin
      buf := buf + inConflictedContent.Substring(a, inConflictedContent.Length - a);

      WriteConflictContent(inFileName, buf);

      Break;
    End;

    buf := buf + inConflictedContent.Substring(a, ourindex - a);

    a := ourindex;

    SkipToEOL;

    ourpart := inConflictedContent.Substring(a, separatorindex - a);

    a := separatorindex;

    SkipToEOL;

    theirpart := inConflictedContent.Substring(a, theirindex - a);

    a := theirindex;

    SkipToEOL;

    theirindex := a;

    choice := ccAbort;

    _onblockconflict(inFileName, ourpart, theirpart, choice);

    Case choice Of
      ccTheirs:
        buf := buf + theirpart;
      ccOurs:
        buf := buf + ourpart;
      ccAbort:
        Exit;
    End;
  Until False;

  Result := True;
End;

Procedure TAEGitRepository.SetRepoDir(Const inRepoDir: String);
Begin
  If inRepoDir = _repodir Then
    Exit;

  If Assigned(LibGit2Repository) Then
    Self.CloseGitRepository;

  _repodir := inRepoDir;

  Self.OpenGitRepository;
End;

initialization
  InitLibGit2;

finalization
  UnregisterWorkTreeEncodingFilter(nil);
  ShutdownLibgit2;

End.
