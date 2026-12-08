{
  AEGitRepository © 2026 by Akos Eigler is licensed under CC BY 4.0.
  To view a copy of this license, visit http://creativecommons.org/licenses/by/4.0/

  This license requires that reusers give credit to the creator. It allows reusers to distribute, remix, adapt,
  and build upon the material in any medium or format, even for commercial purposes.
}

Unit AE.GitRepository.CommitBasedFile;

Interface

Uses AE.GitRepository.FileObject, AE.GitRepository.TypeDef, AE.GitRepository.Context, libgit2, System.SysUtils;

Type
  TAEGitCommitBasedFile = Class(TAEGitRepositoryFile)
  strict protected
    Function GetCommit(Const inRepository: Pgit_repository): Pgit_commit; Virtual; Abstract;
    Function GetDiffString(Const inEncoding: TEncoding): String; Override;
    Function InternalGetOriginalContent(Const inEncoding: TEncoding): String; Override;
  End;

Implementation

Function TAEGitCommitBasedFile.GetDiffString(Const inEncoding: TEncoding): String;
Var
  commit: Pgit_commit;
Begin
  Result := '';

  commit := Self.GetCommit(Context.Repository);
  Try
    Result := Self.GetPatchFromCommit(commit, [Self.GitPath], Context.Repository, TEncoding.UTF8);
  Finally
    git_commit_free(commit);

    Context.DoLibGit2Call('git_commit_free');
  End;
End;

Function TAEGitCommitBasedFile.InternalGetOriginalContent(Const inEncoding: TEncoding): String;
Var
  commit, parent: Pgit_commit;
  parenttree: Pgit_tree;
  parentcount: Cardinal;
Begin
  Result := '';

  commit := Self.GetCommit(Context.Repository);
  Try
    parentcount := git_commit_parentcount(commit);

    Context.DoLibGit2Call('git_commit_parentcount');

    If parentcount = 0 Then
      Exit;

    Context.HandleLibGit2Output('git_commit_parent', git_commit_parent(@parent, commit, 0));
    Try
      Context.HandleLibGit2Output('git_commit_tree', git_commit_tree(@parenttree, parent));
      Try
        Result := Self.GetFileContentFromTree(parenttree, Self.GitPath, Context.Repository, TEncoding.UTF8);
      Finally
        git_tree_free(parenttree);

        Context.DoLibGit2Call('git_tree_free');
      End;
    Finally
      git_commit_free(parent);

      Context.DoLibGit2Call('git_commit_free');
    End;
  Finally
    git_commit_free(commit);

    Context.DoLibGit2Call('git_commit_free');
  End;
End;

End.
