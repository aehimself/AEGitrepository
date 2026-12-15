{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}

Unit AE.GitRepository.WorkTreeFile;

Interface

Uses AE.GitRepository.FileObject, AE.GitRepository.TypeDef, AE.GitRepository.Context, System.SysUtils;

Type
  TAEGitWorkTreeFile = Class(TAEGitRepositoryFile)
  strict protected
    Function CacheDiffs: Boolean; Override;
    Function GetDiffString(Const inEncoding: TEncoding): String; Override;
    Function InternalGetOriginalContent(Const inEncoding: TEncoding): String; Override;
  public
    Function GetEffectiveWorkTreeEncoding(Var outOwned: Boolean): TEncoding;
    Procedure Revert;
    Procedure Stage;
    Procedure Unstage;
  End;

Implementation

Uses libgit2, AE.GitRepository.Encoding;

Function TAEGitWorkTreeFile.GetDiffString(Const inEncoding: TEncoding): String;
Begin
  Result := Self.GetPatchFromWorkTree([Self.GitPath], Self.Status In AEGITSTAGEDFILESTATUSES, inEncoding);
End;

Function TAEGitWorkTreeFile.GetEffectiveWorkTreeEncoding(Var outOwned: Boolean): TEncoding;
Var
  value: PAnsiChar;
  explicitencoding: TEncoding;
Begin
  outOwned := False;

  explicitencoding := Context.GetWorkTreeEncoding(Self.GitPath);

  If Assigned(explicitencoding) Then
    Exit(explicitencoding);

  Context.HandleLibGit2Output('git_attr_cache_flush', git_attr_cache_flush(Context.Repository));
  
  Context.HandleLibGit2Output('git_attr_get', git_attr_get(@value, Context.Repository, GIT_ATTR_CHECK_FILE_THEN_INDEX, PAnsiChar(UTF8String(Self.GitPath)), 'working-tree-encoding'));

  If Context.HandleLibGit2Bool('git_attr_has_value', git_attr_has_value(value)) Then
  Begin
    Result := GetWorkTreeEncoding(String(UTF8String(value)));

    outOwned := True;
  End
  Else
  Begin
    Result := Context.GetBlobEncoding(Self.GitPath);

    If Not Assigned(Result) Then
      Result := TEncoding.UTF8;
  End;
End;

Function TAEGitWorkTreeFile.InternalGetOriginalContent(Const inEncoding: TEncoding): String;
Var
  index: Pgit_index;
  entry: Pgit_index_entry;
  headtree: Pgit_object;
  stage: Integer;
Begin
  Result := '';

  // Staged diffs are HEAD to index, unstaged ones are index to workdir
  If Self.Status In AEGITSTAGEDFILESTATUSES Then
  Begin
    Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@headtree, Context.Repository, 'HEAD^{tree}'));
    Try
      Result := Self.GetFileContentFromTree(Pgit_tree(headtree), Self.GitPath, Context.Repository, inEncoding);
    Finally
      git_object_free(headtree);

      Context.DoLibGit2Call('git_object_free');
    End;

    Exit;
  End;

  Context.HandleLibGit2Output('git_repository_index', git_repository_index(@index, Context.Repository));
  Try
    stage := 0;

    If Self.Status = gfsConflicted Then
      stage := 2;

    entry := git_index_get_bypath(index, PAnsiChar(UTF8String(Self.GitPath)), stage);

    Context.DoLibGit2Call('git_index_get_bypath');

    If Assigned(entry) Then
      Result := Self.GetBlobContent(@entry.id, Context.Repository, inEncoding);
  Finally
    git_index_free(index);

    Context.DoLibGit2Call('git_index_free');
  End;
End;

Function TAEGitWorkTreeFile.CacheDiffs: Boolean;
Begin
  Result := False;
End;

Procedure TAEGitWorkTreeFile.Revert;
Begin
  Context.RevertFile(Self.GitPath);
End;

Procedure TAEGitWorkTreeFile.Stage;
Begin
  Context.StageFile(Self.GitPath);
End;

Procedure TAEGitWorkTreeFile.Unstage;
Begin
  Context.UnstageFile(Self.GitPath);
End;

End.
