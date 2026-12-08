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
  strict private
    Function GetEncodedWorkTreeDiff(Const inEncoding: TEncoding): String;
  strict protected
    Function CacheDiffs: Boolean; Override;
    Function GetDiffString(Const inEncoding: TEncoding): String; Override;
    Function InternalGetOriginalContent(Const inEncoding: TEncoding): String; Override;
  public
    Procedure Revert;
    Procedure Stage;
    Procedure Unstage;
  End;

Implementation

Uses System.IOUtils, libgit2, AE.GitRepository.Exception;

Function TAEGitWorkTreeFile.GetDiffString(Const inEncoding: TEncoding): String;
Begin
  If (Self.Status = gfsModified) And (inEncoding.CodePage <> TEncoding.UTF8.CodePage) Then
    Result := GetEncodedWorkTreeDiff(inEncoding)
  Else If Self.Status In [gfsNew, gfsUntracked] Then
    Result := Self.GetPatchFromWorkTree([Self.GitPath], False, inEncoding)
  Else
    Result := Self.GetPatchFromWorkTree([Self.GitPath], Self.Status In AEGITSTAGEDFILESTATUSES, TEncoding.UTF8);
End;

Function TAEGitWorkTreeFile.GetEncodedWorkTreeDiff(Const inEncoding: TEncoding): String;
Var
  index: Pgit_index;
  entry: Pgit_index_entry;
  blob: Pgit_blob;
  filters: Pgit_filter_list;
  patch: Pgit_patch;
  diff: Pgit_diff;
  delta: Pgit_diff_delta;
  options: git_diff_options;
  filtered, output, metadata: git_buf;
  workdir, pathptr: PAnsiChar;
  gitpath: UTF8String;
  raw, utf8: TBytes;
  buffer: Pointer;
  size: NativeUInt;
  oldmode, newmode: Cardinal;
  header, line: String;
  start, finish: Integer;
  empty, b: Byte;

  Function ModeName(Const inMode: Cardinal): String;
  Begin
    If inMode = GIT_FILEMODE_BLOB_EXECUTABLE Then
      Result := '100755'
    Else
      Result := '100644';
  End;

Begin
  gitpath := UTF8String(Self.GitPath);

  Context.HandleLibGit2Output('git_repository_index', git_repository_index(@index, Context.Repository));
  Try
    entry := git_index_get_bypath(index, PAnsiChar(gitpath), 0);
    Context.DoLibGit2Call('git_index_get_bypath');

    If Not Assigned(entry) Then
      Raise EAEGitException.Create('File is missing from the index: ' + Self.GitPath);

    oldmode := entry.mode;
    newmode := oldmode;
    header := '';
    pathptr := PAnsiChar(gitpath);

    If (oldmode <> GIT_FILEMODE_BLOB) And (oldmode <> GIT_FILEMODE_BLOB_EXECUTABLE) Then
    Begin
      Result := Self.GetPatchFromWorkTree([Self.GitPath], False, inEncoding);

      Exit;
    End;
   
    Context.HandleLibGit2Output('git_diff_options_init', git_diff_options_init(@options, GIT_DIFF_OPTIONS_VERSION));

    options.flags := GIT_DIFF_DISABLE_PATHSPEC_MATCH;
    options.pathspec.count := 1;
    options.pathspec.strings := @pathptr;

    Context.HandleLibGit2Output('git_diff_index_to_workdir', git_diff_index_to_workdir(@diff, Context.Repository, index, @options));
    Try
      delta := git_diff_get_delta(diff, 0);

      Context.DoLibGit2Call('git_diff_get_delta');

      If Assigned(delta) Then
      Begin
        newmode := delta.new_file.mode;

        If (newmode <> GIT_FILEMODE_BLOB) And (newmode <> GIT_FILEMODE_BLOB_EXECUTABLE) Then
        Begin
          Result := Self.GetPatchFromWorkTree([Self.GitPath], False, inEncoding);

          Exit;
        End;

        If newmode <> oldmode Then
        Begin
          FillChar(metadata, SizeOf(metadata), 0);
          Try
            Context.HandleLibGit2Output('git_diff_to_buf', git_diff_to_buf(@metadata, diff, GIT_DIFF_FORMAT_PATCH));

            size := 0;

            While (size < metadata.size) And (PByte(NativeUInt(metadata.ptr) + size)^ <> 10) Do
              Inc(size);

            SetLength(utf8, NativeInt(size));

            If size > 0 Then
              Move(metadata.ptr^, utf8[0], NativeInt(size));

            header := TEncoding.UTF8.GetString(utf8);
          Finally
            git_buf_dispose(@metadata);

            Context.DoLibGit2Call('git_buf_dispose');
          End;
        End;
      End;
    Finally
      git_diff_free(diff);

      Context.DoLibGit2Call('git_diff_free');
    End;

    workdir := git_repository_workdir(Context.Repository);

    Context.DoLibGit2Call('git_repository_workdir');

    If Not Assigned(workdir) Then
      Raise EAEGitException.Create('The repository has no working directory!');

    raw := TFile.ReadAllBytes(TPath.Combine(String(UTF8String(workdir)), Self.GitPath.Replace('/', '\')));

    For b In raw Do
      If b = 0 Then
      Begin
        Result := Self.GetPatchFromWorkTree([Self.GitPath], False, inEncoding);
        Exit;
      End;

    utf8 := TEncoding.UTF8.GetBytes(inEncoding.GetString(raw));

    Context.HandleLibGit2Output('git_blob_lookup', git_blob_lookup(@blob, Context.Repository, @entry.id));
    Try
      Try
        If git_blob_is_binary(blob) <> 0 Then
        Begin
          Result := Self.GetPatchFromWorkTree([Self.GitPath], False, inEncoding);
          Exit;
        End;
      Finally
        Context.DoLibGit2Call('git_blob_is_binary');
      End;

      filters := nil;

      Context.HandleLibGit2Output('git_filter_list_load', git_filter_list_load(@filters, Context.Repository, blob, PAnsiChar(gitpath), GIT_FILTER_TO_ODB, 0));
      Try
        FillChar(filtered, SizeOf(filtered), 0);
        Try
          empty := 0;
          buffer := @empty;
          size := Length(utf8);

          If size > 0 Then
            buffer := @utf8[0];

          If Assigned(filters) Then
          Begin
            Context.HandleLibGit2Output('git_filter_list_apply_to_buffer', git_filter_list_apply_to_buffer(@filtered, filters, PAnsiChar(buffer), size));

            buffer := filtered.ptr;
            size := filtered.size;
          End;

          Context.HandleLibGit2Output('git_diff_options_init', git_diff_options_init(@options, GIT_DIFF_OPTIONS_VERSION));
          Context.HandleLibGit2Output('git_patch_from_blob_and_buffer', git_patch_from_blob_and_buffer(@patch, blob, PAnsiChar(gitpath), buffer, size, PAnsiChar(gitpath), @options));
          Try
            FillChar(output, SizeOf(output), 0);
            Try
              Context.HandleLibGit2Output('git_patch_to_buf', git_patch_to_buf(@output, patch));

              SetLength(utf8, NativeInt(output.size));

              If output.size > 0 Then
                Move(output.ptr^, utf8[0], NativeInt(output.size));

              Result := TEncoding.UTF8.GetString(utf8);

              If Not Result.IsEmpty And ((oldmode <> GIT_FILEMODE_BLOB) Or (newmode <> oldmode)) Then
              Begin
                start := Result.IndexOf(#10'index ');

                If start >= 0 Then
                Begin
                  Inc(start);

                  finish := Result.IndexOf(#10, start);

                  If finish < 0 Then
                    Raise EAEGitException.Create('Invalid patch index header!');

                  line := Result.Substring(start, finish - start);

                  If Not line.EndsWith(' 100644') Then
                    Raise EAEGitException.Create('Unexpected patch file mode!');

                  line := line.Substring(0, line.Length - 7);

                  If oldmode = newmode Then
                    line := line + ' ' + ModeName(oldmode);

                  Result := Result.Substring(0, start) + line + Result.Substring(finish);
                End
                Else
                  Raise EAEGitException.Create('Missing patch index header!');
              End;

              If oldmode <> newmode Then
              Begin
                If Result.IsEmpty Then
                  Result := header + #10
                Else If Result.IndexOf(#10) < 0 Then
                  Raise EAEGitException.Create('Invalid patch file header!');

                start := Result.IndexOf(#10) + 1;

                Result := Result.Insert(start, 'old mode ' + ModeName(oldmode) + #10 + 'new mode ' + ModeName(newmode) + #10);
              End;
            Finally
              git_buf_dispose(@output);

              Context.DoLibGit2Call('git_buf_dispose');
            End;
          Finally
            git_patch_free(patch);

            Context.DoLibGit2Call('git_patch_free');
          End;
        Finally
          git_buf_dispose(@filtered);

          Context.DoLibGit2Call('git_buf_dispose');
        End;
      Finally
        If Assigned(filters) Then
        Begin
          git_filter_list_free(filters);

          Context.DoLibGit2Call('git_filter_list_free');
        End;
      End;
    Finally
      git_blob_free(blob);

      Context.DoLibGit2Call('git_blob_free');
    End;
  Finally
    git_index_free(index);
    
    Context.DoLibGit2Call('git_index_free');
  End;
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
