{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}

Unit AE.GitRepository.FileObject;

Interface

Uses AE.GitRepository.ContextedObject, AE.GitRepository.TypeDef, AE.Gitrepository.Context, AE.GitRepository.Diff, System.SysUtils;

Type
  TAEGitRepositoryFile = Class(TAEGitRepositoryContextedObject)
  strict private
    _diff: TAEGitDiff;
    _contentencoding: TEncoding;
    _gitpath: String;
    _originalcontent: String;
    _status: TAEGitFileStatus;
    Procedure SetContentEncoding(Const inEncoding: TEncoding);
  strict protected
    Function CacheDiffs: Boolean; Virtual;
    Function GetDiff: TAEGitDiff; Virtual;
    Function GetDiffString(Const inEncoding: TEncoding): String; Virtual; Abstract;
    Function GetOriginalContent: String; Virtual;
    Function InternalGetOriginalContent(Const inEncoding: TEncoding): String; Virtual; Abstract;
    Function OverridesWorkTreeEncoding: Boolean; Virtual;
  public
    Constructor Create(Const inContext: TAEGitRepositoryContext; Const inGitPath: String; Const inStatus: TAEGitFileStatus); ReIntroduce; Virtual;
    Destructor Destroy; Override;
    Function GetEffectiveContentEncoding(Var outOwned: Boolean): TEncoding;
    Property ContentEncoding: TEncoding Read _contentencoding Write SetContentEncoding;
    Property Diff: TAEGitDiff Read GetDiff;
    Property GitPath: String Read _gitpath;
    Property OriginalContent: String Read GetOriginalContent;
    Property Status: TAEGitFileStatus Read _status;
  End;

Implementation

Uses libgit2, AE.GitRepository.Encoding;

Constructor TAEGitRepositoryFile.Create(Const inContext: TAEGitRepositoryContext; Const inGitPath: String; Const inStatus: TAEGitFileStatus);
Begin
  inherited Create(inContext);

  _diff := TAEGitDiff.Create(Self.CacheDiffs);
  _gitpath := inGitPath;
  _status := inStatus;
End;

Function TAEGitRepositoryFile.CacheDiffs: Boolean;
Begin
  Result := True;
End;

Destructor TAEGitRepositoryFile.Destroy;
Begin
  If OverridesWorkTreeEncoding Then
    SetWorkTreeEncodingOverride(Self, nil, '', nil);

  FreeAndNil(_diff);

  inherited;
End;

Function TAEGitRepositoryFile.GetDiff: TAEGitDiff;
Var
  patch, content: String;
Begin
  If Not _diff.IsCached Or Not Assigned(_contentencoding) Then
  Begin
    patch := Self.GetDiffString(_contentencoding);
    content := Self.OriginalContent;

    _diff.FullContent := content;
    _diff.AsString := patch;
  End;

  Result := _diff;
End;

Procedure TAEGitRepositoryFile.SetContentEncoding(Const inEncoding: TEncoding);
Begin
  If _contentencoding = inEncoding Then
    Exit;

  If OverridesWorkTreeEncoding Then
    SetWorkTreeEncodingOverride(Self, Context.Repository, _gitpath, inEncoding);

  _contentencoding := inEncoding;
  _originalcontent := '';

  _diff.AsString := '';
  _diff.FullContent := '';
End;

Function TAEGitRepositoryFile.OverridesWorkTreeEncoding: Boolean;
Begin
  Result := False;
End;

Function TAEGitRepositoryFile.GetEffectiveContentEncoding(Var outOwned: Boolean): TEncoding;
Var
  value: PAnsiChar;
Begin
  outOwned := False;

  If Assigned(_contentencoding) Then
    Result := _contentencoding
  Else
  Begin
    Context.HandleLibGit2Output('git_attr_cache_flush', git_attr_cache_flush(Context.Repository));

    Context.HandleLibGit2Output('git_attr_get', git_attr_get(@value, Context.Repository, GIT_ATTR_CHECK_FILE_THEN_INDEX, PAnsiChar(UTF8String(_gitpath)), 'working-tree-encoding'));

    If Context.HandleLibGit2Bool('git_attr_has_value', git_attr_has_value(value)) Then
    Begin
      Result := GetWorkTreeEncoding(String(UTF8String(value)));

      outOwned := True;
    End
    Else
      Result := TEncoding.UTF8;
  End;
End;

Function TAEGitRepositoryFile.GetOriginalContent: String;
Begin
  If Not CacheDiffs Or Not Assigned(_contentencoding) Then
    Result := InternalGetOriginalContent(_contentencoding)
  Else
  Begin
    If _originalcontent.IsEmpty Then
      _originalcontent := InternalGetOriginalContent(_contentencoding);

    Result := _originalcontent;
  End;
End;

End.
