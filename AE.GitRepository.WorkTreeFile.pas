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
    Function OverridesWorkTreeEncoding: Boolean; Override;
  public
    Procedure Revert;
    Procedure Stage;
    Procedure Unstage;
  End;

Implementation

Uses libgit2;

Function TAEGitWorkTreeFile.GetDiffString(Const inEncoding: TEncoding): String;
Begin
  Result := Self.GetPatchFromWorkTree([Self.GitPath], Self.Status In AEGITSTAGEDFILESTATUSES, TEncoding.UTF8);
End;

Function TAEGitWorkTreeFile.OverridesWorkTreeEncoding: Boolean;
Begin
  Result := True;
End;

Function TAEGitWorkTreeFile.InternalGetOriginalContent(Const inEncoding: TEncoding): String;
Var
  index: Pgit_index;
  entry: Pgit_index_entry;
  headtree: Pgit_object;
Begin
  Result := '';

  // Staged diffs are HEAD to index, unstaged ones are index to workdir
  If Self.Status In AEGITSTAGEDFILESTATUSES Then
  Begin
    Context.HandleLibGit2Output('git_revparse_single', git_revparse_single(@headtree, Context.Repository, 'HEAD^{tree}'));
    Try
      Result := Self.GetFileContentFromTree(Pgit_tree(headtree), Self.GitPath, Context.Repository, TEncoding.UTF8);
    Finally
      git_object_free(headtree);

      Context.DoLibGit2Call('git_object_free');
    End;

    Exit;
  End;

  Context.HandleLibGit2Output('git_repository_index', git_repository_index(@index, Context.Repository));
  Try
    entry := git_index_get_bypath(index, PAnsiChar(UTF8String(Self.GitPath)), 0);

    Context.DoLibGit2Call('git_index_get_bypath');

    If Assigned(entry) Then
      Result := Self.GetBlobContent(@entry.id, Context.Repository, TEncoding.UTF8);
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
