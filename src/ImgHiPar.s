	.file "ImgHiPar.pas"
# Begin asmlist al_procedures

.section .text.n_imghipar_$$_readsmallfile$ansistring$$ansistring
	.balign 16,0x90
	.type	IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING,@function
IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING:
.Lc1:
# Temps allocated between rsp+4128 and rsp+4320
# [ImgHiPar.pas]
# [90] begin
	leaq	-4328(%rsp),%rsp
.Lc3:
# Var FileName located at rsp+0, size=OS_64
# Var $result located at rsp+8, size=OS_64
# Var FS located at rsp+16, size=OS_64
# Var Buf located at rsp+24, size=OS_NO
# Var N located at rsp+4120, size=OS_S32
# Var L located at rsp+4124, size=OS_S32
	movq	%rdi,8(%rsp)
	movq	%rsi,(%rsp)
# [91] Result := '';
	movq	8(%rsp),%rdi
	xorl	%esi,%esi
	call	fpc_ansistr_assign
# [92] if not FileExists(FileName) then Exit;
	movq	(%rsp),%rdi
	movb	$1,%sil
	call	SYSUTILS_$$_FILEEXISTS$RAWBYTESTRING$BOOLEAN$$BOOLEAN
	testb	%al,%al
	je	.Lj3
# [93] try
	leaq	4128(%rsp),%rdx
	leaq	4152(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,4216(%rsp)
	testl	%eax,%eax
	jne	.Lj11
# [94] FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
	movq	(%rsp),%rdx
	movl	$64,%ecx
	movl	$1,%esi
	movq	$VMT_$CLASSES_$$_TFILESTREAM,%rdi
	call	CLASSES$_$TFILESTREAM_$__$$_CREATE$ANSISTRING$WORD$$TFILESTREAM
	movq	%rax,16(%rsp)
# [95] try
	leaq	4224(%rsp),%rdx
	leaq	4248(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,4312(%rsp)
	testl	%eax,%eax
	jne	.Lj13
	.balign 8,0x90
.Lj15:
# [97] N := FS.Read(Buf[0], SizeOf(Buf));
	leaq	24(%rsp),%rsi
	movq	16(%rsp),%rdi
	movl	$4096,%edx
	movq	16(%rsp),%rax
	movq	(%rax),%rax
	call	*256(%rax)
	movl	%eax,4120(%rsp)
# [98] if N > 0 then
	testl	%eax,%eax
	jng	.Lj19
# [100] L := Length(Result);
	movq	8(%rsp),%rax
	movq	(%rax),%rax
	testq	%rax,%rax
	je	.Lj20
	movq	-8(%rax),%rax
.Lj20:
	movl	%eax,4124(%rsp)
# [101] SetLength(Result, L + N);
	movslq	4124(%rsp),%rax
	movslq	4120(%rsp),%rdx
	leaq	(%rax,%rdx),%rsi
	movq	8(%rsp),%rdi
	xorl	%edx,%edx
	call	fpc_ansistr_setlength
# [102] Move(Buf[0], Result[L + 1], N);
	movq	8(%rsp),%rdi
	call	fpc_ansistr_unique
	movslq	4124(%rsp),%rdx
	addq	$1,%rdx
	leaq	-1(%rax,%rdx,1),%rsi
	movslq	4120(%rsp),%rdx
	leaq	24(%rsp),%rdi
	call	SYSTEM_$$_MOVE$formal$formal$INT64
.Lj19:
# [104] until (N <= 0) or (Length(Result) > 4 * 1024 * 1024);
	cmpl	$0,4120(%rsp)
	jle	.Lj17
	movq	8(%rsp),%rax
	movq	(%rax),%rax
	testq	%rax,%rax
	je	.Lj24
	movq	-8(%rax),%rax
.Lj24:
	cmpq	$4194304,%rax
	jng	.Lj15
.Lj17:
.Lj13:
	call	fpc_popaddrstack
# [106] FS.Free;
	movq	16(%rsp),%rdi
	call	SYSTEM$_$TOBJECT_$__$$_FREE
	movq	4312(%rsp),%rax
	testq	%rax,%rax
	je	.Lj12
	call	fpc_reraise
.Lj12:
.Lj11:
	call	fpc_popaddrstack
	movq	4216(%rsp),%rax
	testq	%rax,%rax
	je	.Lj9
	leaq	4224(%rsp),%rdx
	leaq	4256(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,4248(%rsp)
	testl	%eax,%eax
	jne	.Lj25
# [109] Result := '';
	movq	8(%rsp),%rdi
	xorl	%esi,%esi
	call	fpc_ansistr_assign
.Lj25:
	call	fpc_popaddrstack
	movq	4248(%rsp),%rax
	testq	%rax,%rax
	je	.Lj26
	call	fpc_raise_nested
.Lj26:
	call	fpc_doneexception
.Lj9:
.Lj3:
# [111] end;
	leaq	4328(%rsp),%rsp
	ret
.Lc2:
.Le0:
	.size	IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING, .Le0 - IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING

.section .text.n_imghipar_$$_countrangelist$ansistring$$longint
	.balign 16,0x90
	.type	IMGHIPAR_$$_COUNTRANGELIST$ANSISTRING$$LONGINT,@function
IMGHIPAR_$$_COUNTRANGELIST$ANSISTRING$$LONGINT:
.Lc4:
# [118] begin
	pushq	%rbx
	pushq	%r12
# Var $result located in register eax
# Var I located in register eax
# Var A located in register r8d
# Var B located in register r9d
# Var N located in register eax
# Var HaveA located in register r10b
# Var HaveB located in register r11b
# Var InB located in register bl
# Var S located in register rdi
# Var $result located in register eax
# [119] Result := 0;
	xorl	%eax,%eax
# Var I located in register ecx
# [120] I := 1;
	movl	$1,%ecx
# Var N located in register r12d
# [121] N := 0;
	xorl	%r12d,%r12d
# [122] while I <= Length(S) do
	jmp	.Lj30
	.balign 8,0x90
# [124] while (I <= Length(S)) and (S[I] in [' ', #9]) do Inc(I);
	jmp	.Lj33
	.balign 8,0x90
.Lj32:
	addl	$1,%ecx
.Lj33:
	movslq	%ecx,%rdx
	movq	%rdi,%rsi
	testq	%rdi,%rdi
	je	.Lj35
	movq	-8(%rsi),%rsi
.Lj35:
	cmpq	%rsi,%rdx
	jnle	.Lj34
	movslq	%ecx,%rdx
	movzbl	-1(%rdi,%rdx,1),%edx
	cmpl	$9,%edx
	je	.Lj32
	cmpl	$32,%edx
	je	.Lj32
	je	.Lj32
.Lj34:
# [125] if (I > Length(S)) or (S[I] in [#10, #13]) then Break;
	movslq	%ecx,%rdx
	movq	%rdi,%rsi
	testq	%rdi,%rdi
	je	.Lj40
	movq	-8(%rsi),%rsi
.Lj40:
	cmpq	%rsi,%rdx
	jg	.Lj31
	movslq	%ecx,%rdx
	movzbl	-1(%rdi,%rdx,1),%edx
	cmpl	$10,%edx
	je	.Lj31
	cmpl	$13,%edx
	je	.Lj31
	je	.Lj31
# [126] A := 0; B := 0; HaveA := False; HaveB := False; InB := False;
	xorl	%r8d,%r8d
	xorl	%r9d,%r9d
	xorb	%r10b,%r10b
	xorb	%r11b,%r11b
	xorb	%bl,%bl
# [127] while (I <= Length(S)) and (S[I] in ['0'..'9', '-']) do
	jmp	.Lj46
	.balign 8,0x90
.Lj45:
# [129] if S[I] = '-' then
	movslq	%ecx,%rdx
	cmpb	$45,-1(%rdi,%rdx,1)
	jne	.Lj49
# [131] if InB then Exit;
	testb	%bl,%bl
	jne	.Lj27
# [132] InB := True;
	movb	$1,%bl
	jmp	.Lj52
.Lj49:
# [134] else if InB then
	testb	%bl,%bl
	je	.Lj54
# [136] if B < 100000 then B := B * 10 + Ord(S[I]) - 48;
	cmpl	$100000,%r9d
	jnl	.Lj56
	imull	$10,%r9d,%esi
	movslq	%ecx,%rdx
	movzbl	-1(%rdi,%rdx,1),%edx
	addl	%esi,%edx
	subl	$48,%edx
	movl	%edx,%r9d
.Lj56:
# [137] HaveB := True;
	movb	$1,%r11b
	jmp	.Lj57
.Lj54:
# [141] if A < 100000 then A := A * 10 + Ord(S[I]) - 48;
	cmpl	$100000,%r8d
	jnl	.Lj59
	imull	$10,%r8d,%esi
	movslq	%ecx,%rdx
	movzbl	-1(%rdi,%rdx,1),%edx
	addl	%esi,%edx
	subl	$48,%edx
	movl	%edx,%r8d
.Lj59:
# [142] HaveA := True;
	movb	$1,%r10b
.Lj57:
.Lj52:
# [144] Inc(I);
	addl	$1,%ecx
.Lj46:
	movslq	%ecx,%rdx
	movq	%rdi,%rsi
	testq	%rdi,%rdi
	je	.Lj60
	movq	-8(%rsi),%rsi
.Lj60:
	cmpq	%rsi,%rdx
	jnle	.Lj47
	movslq	%ecx,%rdx
	movzbl	-1(%rdi,%rdx,1),%edx
	cmpl	$45,%edx
	stc
	je	.Lj64
	subl	$48,%edx
	cmpl	$10,%edx
.Lj64:
	jc	.Lj45
.Lj47:
# [146] if not HaveA then Exit;
	testb	%r10b,%r10b
	je	.Lj27
# [147] if InB then
	testb	%bl,%bl
	je	.Lj68
# [149] if not HaveB or (B < A) then Exit;
	testb	%r11b,%r11b
	je	.Lj27
	cmpl	%r9d,%r8d
	jg	.Lj27
# [150] Inc(N, B - A + 1);
	movl	%r9d,%edx
	subl	%r8d,%edx
	addl	$1,%edx
	addl	%edx,%r12d
	jmp	.Lj72
.Lj68:
# [152] else Inc(N);
	addl	$1,%r12d
.Lj72:
# [153] if (I <= Length(S)) and (S[I] = ',') then Inc(I)
	movslq	%ecx,%rdx
	movq	%rdi,%rsi
	testq	%rdi,%rdi
	je	.Lj73
	movq	-8(%rsi),%rsi
.Lj73:
	cmpq	%rsi,%rdx
	jnle	.Lj75
	movslq	%ecx,%rdx
	cmpb	$44,-1(%rdi,%rdx,1)
	jne	.Lj75
	addl	$1,%ecx
	jmp	.Lj77
.Lj75:
# [154] else if (I <= Length(S)) and not (S[I] in [#10, #13, ' ', #9]) then Exit;
	movslq	%ecx,%rdx
	movq	%rdi,%rsi
	testq	%rdi,%rdi
	je	.Lj78
	movq	-8(%rsi),%rsi
.Lj78:
	cmpq	%rsi,%rdx
	jnle	.Lj80
	movslq	%ecx,%rdx
	movzbl	-1(%rdi,%rdx,1),%edx
	subl	$9,%edx
	cmpl	$2,%edx
	jb	.Lj82
	cmpl	$4,%edx
	stc
	je	.Lj82
	cmpl	$23,%edx
	stc
	je	.Lj82
	clc
.Lj82:
	jnc	.Lj27
.Lj80:
.Lj77:
.Lj30:
	movslq	%ecx,%rdx
	movq	%rdi,%rsi
	testq	%rdi,%rdi
	je	.Lj83
	movq	-8(%rsi),%rsi
.Lj83:
	cmpq	%rsi,%rdx
	jle	.Lj33
.Lj31:
# Var N located in register r12d
# [156] Result := N;
	movl	%r12d,%eax
.Lj27:
# [157] end;
	popq	%r12
	popq	%rbx
	ret
.Lc5:
.Le1:
	.size	IMGHIPAR_$$_COUNTRANGELIST$ANSISTRING$$LONGINT, .Le1 - IMGHIPAR_$$_COUNTRANGELIST$ANSISTRING$$LONGINT

.section .text.n_imghipar_$$_linevalue$ansistring$ansistring$$ansistring
	.balign 16,0x90
	.type	IMGHIPAR_$$_LINEVALUE$ANSISTRING$ANSISTRING$$ANSISTRING,@function
IMGHIPAR_$$_LINEVALUE$ANSISTRING$ANSISTRING$$ANSISTRING:
.Lc6:
# Temps allocated between rsp+0 and rsp+112
# [163] begin
	pushq	%rbx
	pushq	%r12
	pushq	%r13
	pushq	%r14
	leaq	-120(%rsp),%rsp
.Lc8:
# Var P located in register eax
# Var E located in register ecx
	movq	%rdi,%rbx
# Var $result located in register rbx
	movq	%rsi,%r12
# Var S located in register r12
	movq	%rdx,%r13
# Var Key located in register r13
	movq	$0,104(%rsp)
	movq	$0,96(%rsp)
	movq	%rsp,%rdx
	leaq	24(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,88(%rsp)
	testl	%eax,%eax
	jne	.Lj87
# [164] Result := '';
	movq	%rbx,%rdi
	xorl	%esi,%esi
	call	fpc_ansistr_assign
# [165] P := Pos(#10 + Key, #10 + S);
	leaq	96(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	movq	%r12,%rdx
	movl	$65535,%ecx
	movq	$.Ld1,%rsi
	leaq	96(%rsp),%rdi
	call	fpc_ansistr_concat
	movq	96(%rsp),%r14
	leaq	104(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	movq	%r13,%rdx
	movl	$65535,%ecx
	movq	$.Ld1,%rsi
	leaq	104(%rsp),%rdi
	call	fpc_ansistr_concat
	movq	104(%rsp),%rdi
	movl	$1,%edx
	movq	%r14,%rsi
	call	SYSTEM_$$_POS$RAWBYTESTRING$RAWBYTESTRING$INT64$$INT64
# [166] if P = 0 then Exit;
	testl	%eax,%eax
	je	.Lj87
# [167] P := P + Length(Key);
	movslq	%eax,%rdx
	testq	%r13,%r13
	je	.Lj90
	movq	-8(%r13),%r13
.Lj90:
	addq	%r13,%rdx
	movl	%edx,%eax
# [168] while (P <= Length(S)) and (S[P] in [' ', #9, ':']) do Inc(P);
	jmp	.Lj92
	.balign 8,0x90
.Lj91:
	addl	$1,%eax
.Lj92:
	movslq	%eax,%rdx
	movq	%r12,%rcx
	testq	%r12,%r12
	je	.Lj94
	movq	-8(%rcx),%rcx
.Lj94:
	cmpq	%rcx,%rdx
	jnle	.Lj93
	movslq	%eax,%rdx
	movzbl	-1(%r12,%rdx,1),%edx
	cmpl	$9,%edx
	je	.Lj91
	cmpl	$32,%edx
	je	.Lj91
	cmpl	$58,%edx
	je	.Lj91
	je	.Lj91
.Lj93:
# [169] E := P;
	movl	%eax,%ecx
# [170] while (E <= Length(S)) and not (S[E] in [#10, #13]) do Inc(E);
	jmp	.Lj100
	.balign 8,0x90
.Lj99:
	addl	$1,%ecx
.Lj100:
	movslq	%ecx,%rdx
	movq	%r12,%rsi
	testq	%r12,%r12
	je	.Lj102
	movq	-8(%rsi),%rsi
.Lj102:
	cmpq	%rsi,%rdx
	jnle	.Lj101
	movslq	%ecx,%rdx
	movzbl	-1(%r12,%rdx,1),%edx
	cmpl	$10,%edx
	je	.Lj101
	cmpl	$13,%edx
	je	.Lj101
	jne	.Lj99
.Lj101:
# [171] Result := Copy(S, P, E - P);
	movslq	%ecx,%rcx
	movslq	%eax,%rdx
	subq	%rdx,%rcx
	movslq	%eax,%rdx
	movq	%rbx,%rdi
	movq	%r12,%rsi
	call	fpc_ansistr_copy
.Lj87:
	call	fpc_popaddrstack
# [172] end;
	leaq	104(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	leaq	96(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	movq	88(%rsp),%rax
	testq	%rax,%rax
	je	.Lj86
	call	fpc_reraise
.Lj86:
	leaq	120(%rsp),%rsp
	popq	%r14
	popq	%r13
	popq	%r12
	popq	%rbx
	ret
.Lc7:
.Le2:
	.size	IMGHIPAR_$$_LINEVALUE$ANSISTRING$ANSISTRING$$ANSISTRING, .Le2 - IMGHIPAR_$$_LINEVALUE$ANSISTRING$ANSISTRING$$ANSISTRING

.section .text.n_imghipar_$$_cgroupcpulimit$$longint
	.balign 16,0x90
	.type	IMGHIPAR_$$_CGROUPCPULIMIT$$LONGINT,@function
IMGHIPAR_$$_CGROUPCPULIMIT$$LONGINT:
.Lc9:
# Temps allocated between rsp+8 and rsp+120
# [180] begin
	pushq	%rbx
	pushq	%r12
	pushq	%r13
	pushq	%r14
	leaq	-120(%rsp),%rsp
.Lc11:
# Var $result located in register r13d
# Var S located at rsp+0, size=OS_64
# Var P located in register r14d
# Var Quota located in register rbx
# Var Period located in register r12
	movq	$0,(%rsp)
	movq	$0,112(%rsp)
	movq	$0,104(%rsp)
	leaq	8(%rsp),%rdx
	leaq	32(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,96(%rsp)
	testl	%eax,%eax
	jne	.Lj110
# [181] Result := 0;
	xorl	%r13d,%r13d
# [182] Quota := -1;
	movq	$-1,%rbx
# [183] Period := 0;
	xorq	%r12,%r12
# [184] S := Trim(ReadSmallFile('/sys/fs/cgroup/cpu.max'));
	movq	$.Ld2,%rsi
	leaq	104(%rsp),%rdi
	call	IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING
	movq	104(%rsp),%rsi
	movq	%rsp,%rdi
	call	SYSUTILS_$$_TRIM$ANSISTRING$$ANSISTRING
# [185] if S <> '' then
	cmpq	$0,(%rsp)
	je	.Lj112
# [187] P := Pos(' ', S);
	movq	(%rsp),%rsi
	movl	$1,%edx
	movl	$32,%edi
	call	SYSTEM_$$_POS$CHAR$RAWBYTESTRING$INT64$$INT64
	movq	%rax,%r14
# [188] if (P > 0) and (Copy(S, 1, P - 1) <> 'max') then
	testl	%r14d,%r14d
	jng	.Lj116
	movslq	%r14d,%rcx
	subq	$1,%rcx
	movq	(%rsp),%rsi
	movl	$1,%edx
	leaq	104(%rsp),%rdi
	call	fpc_ansistr_copy
	movq	104(%rsp),%rdi
	movq	$.Ld3,%rsi
	call	fpc_ansistr_compare_equal
	testq	%rax,%rax
	je	.Lj116
# [190] Quota := StrToInt64Def(string(Copy(S, 1, P - 1)), -1);
	movslq	%r14d,%rcx
	subq	$1,%rcx
	movq	(%rsp),%rsi
	movl	$1,%edx
	leaq	104(%rsp),%rdi
	call	fpc_ansistr_copy
	movq	104(%rsp),%rdi
	movq	$-1,%rsi
	call	SYSUTILS_$$_STRTOINT64DEF$ANSISTRING$INT64$$INT64
	movq	%rax,%rbx
# [191] Period := StrToInt64Def(string(Trim(Copy(S, P + 1, MaxInt))), 0);
	movslq	%r14d,%r14
	leaq	1(%r14),%rdx
	movq	(%rsp),%rsi
	movl	$2147483647,%ecx
	leaq	112(%rsp),%rdi
	call	fpc_ansistr_copy
	movq	112(%rsp),%rsi
	leaq	104(%rsp),%rdi
	call	SYSUTILS_$$_TRIM$ANSISTRING$$ANSISTRING
	movq	104(%rsp),%rdi
	xorl	%esi,%esi
	call	SYSUTILS_$$_STRTOINT64DEF$ANSISTRING$INT64$$INT64
	movq	%rax,%r12
	jmp	.Lj116
.Lj112:
# [196] S := Trim(ReadSmallFile('/sys/fs/cgroup/cpu/cpu.cfs_quota_us'));
	movq	$.Ld4,%rsi
	leaq	112(%rsp),%rdi
	call	IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING
	movq	112(%rsp),%rsi
	movq	%rsp,%rdi
	call	SYSUTILS_$$_TRIM$ANSISTRING$$ANSISTRING
# [197] if S <> '' then
	cmpq	$0,(%rsp)
	je	.Lj118
# [199] Quota := StrToInt64Def(string(S), -1);
	movq	(%rsp),%rdi
	movq	$-1,%rsi
	call	SYSUTILS_$$_STRTOINT64DEF$ANSISTRING$INT64$$INT64
	movq	%rax,%rbx
# [200] Period := StrToInt64Def(string(Trim(ReadSmallFile('/sys/fs/cgroup/cpu/cpu.cfs_period_us'))), 0);
	movq	$.Ld5,%rsi
	leaq	104(%rsp),%rdi
	call	IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING
	movq	104(%rsp),%rsi
	leaq	112(%rsp),%rdi
	call	SYSUTILS_$$_TRIM$ANSISTRING$$ANSISTRING
	movq	112(%rsp),%rdi
	xorl	%esi,%esi
	call	SYSUTILS_$$_STRTOINT64DEF$ANSISTRING$INT64$$INT64
	movq	%rax,%r12
.Lj118:
.Lj116:
# [203] if (Quota > 0) and (Period > 0) then
	testq	%rbx,%rbx
	jng	.Lj120
	testq	%r12,%r12
	jng	.Lj120
# [205] Quota := (Quota + Period - 1) div Period;
	leaq	(%rbx,%r12),%rax
	subq	$1,%rax
	cqto
	idivq	%r12
	movq	%rax,%rbx
# [206] if Quota > 1024 then Quota := 1024;
	cmpq	$1024,%rbx
	jng	.Lj123
	movl	$1024,%ebx
.Lj123:
# [207] Result := Quota;
	movl	%ebx,%r13d
.Lj120:
.Lj110:
	call	fpc_popaddrstack
# [209] end;
	leaq	112(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	leaq	104(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	movq	%rsp,%rdi
	call	fpc_ansistr_decr_ref
	movq	96(%rsp),%rax
	testq	%rax,%rax
	je	.Lj109
	call	fpc_reraise
.Lj109:
	movl	%r13d,%eax
	leaq	120(%rsp),%rsp
	popq	%r14
	popq	%r13
	popq	%r12
	popq	%rbx
	ret
.Lc10:
.Le3:
	.size	IMGHIPAR_$$_CGROUPCPULIMIT$$LONGINT, .Le3 - IMGHIPAR_$$_CGROUPCPULIMIT$$LONGINT

.section .text.n_imghipar_$$_linuxcpucount$$longint
	.balign 16,0x90
	.type	IMGHIPAR_$$_LINUXCPUCOUNT$$LONGINT,@function
IMGHIPAR_$$_LINUXCPUCOUNT$$LONGINT:
.Lc12:
# Temps allocated between rsp+8 and rsp+128
# [215] begin
	pushq	%rbx
	pushq	%r12
	pushq	%r13
	leaq	-128(%rsp),%rsp
.Lc14:
# Var $result located in register ebx
# Var S located at rsp+0, size=OS_64
# Var N located in register r12d
# Var P located in register r13d
# Var Lim located in register eax
	movq	$0,(%rsp)
	movq	$0,120(%rsp)
	movq	$0,112(%rsp)
	movq	$0,104(%rsp)
	leaq	8(%rsp),%rdx
	leaq	32(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,96(%rsp)
	testl	%eax,%eax
	jne	.Lj127
# [216] Result := CountRangeList(LineValue(ReadSmallFile('/proc/self/status'), 'Cpus_allowed_list'));
	movq	$.Ld6,%rsi
	leaq	112(%rsp),%rdi
	call	IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING
	movq	112(%rsp),%rsi
	movq	$.Ld7,%rdx
	leaq	104(%rsp),%rdi
	call	IMGHIPAR_$$_LINEVALUE$ANSISTRING$ANSISTRING$$ANSISTRING
	movq	104(%rsp),%rdi
	call	IMGHIPAR_$$_COUNTRANGELIST$ANSISTRING$$LONGINT
	movl	%eax,%ebx
# [217] N := CountRangeList(Trim(ReadSmallFile('/sys/devices/system/cpu/online')));
	movq	$.Ld8,%rsi
	leaq	104(%rsp),%rdi
	call	IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING
	movq	104(%rsp),%rsi
	leaq	112(%rsp),%rdi
	call	SYSUTILS_$$_TRIM$ANSISTRING$$ANSISTRING
	movq	112(%rsp),%rdi
	call	IMGHIPAR_$$_COUNTRANGELIST$ANSISTRING$$LONGINT
	movl	%eax,%r12d
# [218] if (N > 0) and ((Result <= 0) or (N < Result)) then Result := N;
	testl	%r12d,%r12d
	jng	.Lj129
	testl	%ebx,%ebx
	jle	.Lj130
	cmpl	%r12d,%ebx
	jng	.Lj129
.Lj130:
	movl	%r12d,%ebx
.Lj129:
# [219] if Result <= 0 then
	testl	%ebx,%ebx
	jnle	.Lj135
# [221] S := ReadSmallFile('/proc/cpuinfo');
	movq	%rsp,%rdi
	movq	$.Ld9,%rsi
	call	IMGHIPAR_$$_READSMALLFILE$ANSISTRING$$ANSISTRING
# [222] N := 0;
	xorl	%r12d,%r12d
# [223] P := Pos(#10'processor', #10 + S);
	leaq	120(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	movq	(%rsp),%rdx
	movl	$65535,%ecx
	movq	$.Ld1,%rsi
	leaq	120(%rsp),%rdi
	call	fpc_ansistr_concat
	movq	120(%rsp),%rsi
	movl	$1,%edx
	movq	$.Ld10,%rdi
	call	SYSTEM_$$_POS$RAWBYTESTRING$RAWBYTESTRING$INT64$$INT64
	movq	%rax,%r13
# [224] while P > 0 do
	jmp	.Lj137
	.balign 8,0x90
.Lj136:
# [226] Inc(N);
	addl	$1,%r12d
# [227] S := Copy(S, P + 9, MaxInt);
	movslq	%r13d,%rax
	leaq	9(%rax),%rdx
	movq	(%rsp),%rsi
	movl	$2147483647,%ecx
	leaq	112(%rsp),%rdi
	call	fpc_ansistr_copy
	movq	112(%rsp),%rsi
	movq	%rsp,%rdi
	call	fpc_ansistr_assign
# [228] P := Pos(#10'processor', S);
	movq	(%rsp),%rsi
	movl	$1,%edx
	movq	$.Ld10,%rdi
	call	SYSTEM_$$_POS$RAWBYTESTRING$RAWBYTESTRING$INT64$$INT64
	movl	%eax,%r13d
.Lj137:
	testl	%r13d,%r13d
	jg	.Lj136
# [230] Result := N;
	movl	%r12d,%ebx
.Lj135:
# [232] Lim := CgroupCpuLimit;
	call	IMGHIPAR_$$_CGROUPCPULIMIT$$LONGINT
# [233] if (Lim > 0) and (Lim < Result) then Result := Lim;
	testl	%eax,%eax
	jng	.Lj140
	cmpl	%eax,%ebx
	cmovgl	%eax,%ebx
.Lj140:
.Lj127:
	call	fpc_popaddrstack
# [234] end;
	leaq	120(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	leaq	112(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	leaq	104(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	movq	%rsp,%rdi
	call	fpc_ansistr_decr_ref
	movq	96(%rsp),%rax
	testq	%rax,%rax
	je	.Lj126
	call	fpc_reraise
.Lj126:
	movl	%ebx,%eax
	leaq	128(%rsp),%rsp
	popq	%r13
	popq	%r12
	popq	%rbx
	ret
.Lc13:
.Le4:
	.size	IMGHIPAR_$$_LINUXCPUCOUNT$$LONGINT, .Le4 - IMGHIPAR_$$_LINUXCPUCOUNT$$LONGINT

.section .text.n_imghipar_$$_hithreadsupport$$boolean
	.balign 16,0x90
.globl	IMGHIPAR_$$_HITHREADSUPPORT$$BOOLEAN
	.type	IMGHIPAR_$$_HITHREADSUPPORT$$BOOLEAN,@function
IMGHIPAR_$$_HITHREADSUPPORT$$BOOLEAN:
.Lc15:
# [242] begin
	pushq	%rbx
	leaq	-288(%rsp),%rsp
.Lc17:
# Var $result located in register al
# Var TM located at rsp+0, size=OS_NO
# Var $result located in register bl
# [243] Result := True;
	movb	$1,%bl
# [247] FillChar(TM, SizeOf(TM), 0);
	movq	%rsp,%rdi
	xorl	%edx,%edx
	movl	$280,%esi
	call	SYSTEM_$$_FILLCHAR$formal$INT64$BYTE
# [248] if not GetThreadManager(TM) or not Assigned(TM.InitManager) then Result := False;
	movq	%rsp,%rdi
	call	SYSTEM_$$_GETTHREADMANAGER$TTHREADMANAGER$$BOOLEAN
	testb	%al,%al
	je	.Lj144
	cmpq	$0,(%rsp)
	jne	.Lj146
.Lj144:
	xorb	%bl,%bl
.Lj146:
# [250] end;
	movb	%bl,%al
	leaq	288(%rsp),%rsp
	popq	%rbx
	ret
.Lc16:
.Le5:
	.size	IMGHIPAR_$$_HITHREADSUPPORT$$BOOLEAN, .Le5 - IMGHIPAR_$$_HITHREADSUPPORT$$BOOLEAN

.section .text.n_imghipar_$$_hicpucount$$longint
	.balign 16,0x90
.globl	IMGHIPAR_$$_HICPUCOUNT$$LONGINT
	.type	IMGHIPAR_$$_HICPUCOUNT$$LONGINT,@function
IMGHIPAR_$$_HICPUCOUNT$$LONGINT:
.Lc18:
# [253] begin
	pushq	%rbx
.Lc20:
# Var $result located in register eax
# Var $result located in register ebx
# [254] Result := CpuCountCache;
	movl	TC_$IMGHIPAR_$$_CPUCOUNTCACHE,%ebx
# [255] if Result > 0 then Exit;
	testl	%ebx,%ebx
	jg	.Lj147
# [258] Result := 1;
	movl	$1,%ebx
# [260] Result := LinuxCpuCount;
	call	IMGHIPAR_$$_LINUXCPUCOUNT$$LONGINT
	movl	%eax,%ebx
# [265] if not HiThreadSupport then Result := 1;
	call	IMGHIPAR_$$_HITHREADSUPPORT$$BOOLEAN
	testb	%al,%al
	jne	.Lj152
	movl	$1,%ebx
.Lj152:
# [272] if Result < 1 then Result := 1;
	cmpl	$1,%ebx
	jnl	.Lj154
	movl	$1,%ebx
.Lj154:
# [273] if Result > 1024 then Result := 1024;
	cmpl	$1024,%ebx
	jng	.Lj156
	movl	$1024,%ebx
.Lj156:
# [274] CpuCountCache := Result;
	movl	%ebx,TC_$IMGHIPAR_$$_CPUCOUNTCACHE
.Lj147:
# [275] end;
	movl	%ebx,%eax
	popq	%rbx
	ret
.Lc19:
.Le6:
	.size	IMGHIPAR_$$_HICPUCOUNT$$LONGINT, .Le6 - IMGHIPAR_$$_HICPUCOUNT$$LONGINT

.section .text.n_imghipar$_$thibandthread_$__$$_execute
	.balign 16,0x90
.globl	IMGHIPAR$_$THIBANDTHREAD_$__$$_EXECUTE
	.type	IMGHIPAR$_$THIBANDTHREAD_$__$$_EXECUTE,@function
IMGHIPAR$_$THIBANDTHREAD_$__$$_EXECUTE:
.Lc21:
# Temps allocated between rsp+12 and rsp+216
# [292] begin
	leaq	-216(%rsp),%rsp
.Lc23:
# Var $self located at rsp+0, size=OS_64
# Var I located at rsp+8, size=OS_S32
	movq	%rdi,(%rsp)
# [293] try
	leaq	16(%rsp),%rdx
	leaq	40(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,104(%rsp)
	testl	%eax,%eax
	jne	.Lj163
# [294] I := First;
	movq	(%rsp),%rax
	movl	120(%rax),%eax
	movl	%eax,8(%rsp)
# [295] while I < Count do
	jmp	.Lj165
	.balign 8,0x90
.Lj164:
# [297] Proc(Ctx, I);
	movq	(%rsp),%rax
	movq	112(%rax),%rdi
	movl	8(%rsp),%esi
	movq	(%rsp),%rax
	call	*104(%rax)
# [298] Inc(I, Step);
	movq	(%rsp),%rax
	movl	124(%rax),%eax
	addl	%eax,8(%rsp)
.Lj165:
	movq	(%rsp),%rax
	movl	128(%rax),%eax
	cmpl	8(%rsp),%eax
	jg	.Lj164
.Lj163:
	call	fpc_popaddrstack
	movq	104(%rsp),%rax
	testq	%rax,%rax
	je	.Lj161
# [305] end;
	movq	$VMT_$SYSUTILS_$$_EXCEPTION,%rdi
	call	fpc_catches
	testq	%rax,%rax
	je	.Lj167
	movq	%rax,112(%rsp)
	leaq	120(%rsp),%rdx
	leaq	144(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,208(%rsp)
	testl	%eax,%eax
	jne	.Lj168
# [303] Err := E.Message;
	movq	112(%rsp),%rax
	movq	8(%rax),%rsi
	movq	(%rsp),%rax
	leaq	136(%rax),%rdi
	call	fpc_ansistr_assign
# [304] ErrClass := ExceptClass(E.ClassType);
	movq	112(%rsp),%rax
	movq	(%rax),%rax
	movq	(%rsp),%rdx
	movq	%rax,144(%rdx)
.Lj168:
	call	fpc_popaddrstack
	movq	208(%rsp),%rax
	testq	%rax,%rax
	je	.Lj170
	call	fpc_raise_nested
.Lj170:
	call	fpc_doneexception
	jmp	.Lj161
.Lj167:
	call	fpc_reraise
.Lj161:
# [307] end;
	leaq	216(%rsp),%rsp
	ret
.Lc22:
.Le7:
	.size	IMGHIPAR$_$THIBANDTHREAD_$__$$_EXECUTE, .Le7 - IMGHIPAR$_$THIBANDTHREAD_$__$$_EXECUTE

.section .text.n_imghipar_$$_workercount$$longint
	.balign 16,0x90
	.type	IMGHIPAR_$$_WORKERCOUNT$$LONGINT,@function
IMGHIPAR_$$_WORKERCOUNT$$LONGINT:
.Lc24:
# [310] begin
	pushq	%rbx
.Lc26:
# Var $result located in register eax
# Var $result located in register ebx
# [311] Result := HiParallelThreads;
	movl	TC_$IMGHIPAR_$$_HIPARALLELTHREADS,%ebx
# [312] if Result <= 0 then Result := HiCpuCount;
	testl	%ebx,%ebx
	jnle	.Lj174
	call	IMGHIPAR_$$_HICPUCOUNT$$LONGINT
	movl	%eax,%ebx
.Lj174:
# [313] if Result > 32 then Result := 32;
	cmpl	$32,%ebx
	jng	.Lj176
	movl	$32,%ebx
.Lj176:
# [314] if Result < 1 then Result := 1;
	cmpl	$1,%ebx
	jnl	.Lj178
	movl	$1,%ebx
.Lj178:
# [315] end;
	movl	%ebx,%eax
	popq	%rbx
	ret
.Lc25:
.Le8:
	.size	IMGHIPAR_$$_WORKERCOUNT$$LONGINT, .Le8 - IMGHIPAR_$$_WORKERCOUNT$$LONGINT

.section .text.n_imghipar_$$_hirunbands$thibandproc$pointer$longint
	.balign 16,0x90
.globl	IMGHIPAR_$$_HIRUNBANDS$THIBANDPROC$POINTER$LONGINT
	.type	IMGHIPAR_$$_HIRUNBANDS$THIBANDPROC$POINTER$LONGINT,@function
IMGHIPAR_$$_HIRUNBANDS$THIBANDPROC$POINTER$LONGINT:
.Lc27:
# [320] begin
	pushq	%rbx
	pushq	%r12
	pushq	%r13
	pushq	%r14
	leaq	-8(%rsp),%rsp
.Lc29:
# Var I located in register r14d
	movq	%rdi,%rbx
# Var Proc located in register rbx
	movq	%rsi,%r12
# Var Ctx located in register r12
	movl	%edx,%r13d
# Var Count located in register r13d
# [321] if Count <= 0 then Exit;
	testl	%r13d,%r13d
	jle	.Lj179
# [322] if Assigned(HiParallel) and (Count > 1) then
	cmpq	$0,TC_$IMGHIPAR_$$_HIPARALLEL
	je	.Lj184
	cmpl	$1,%r13d
	jng	.Lj184
# [324] HiParallel(Proc, Ctx, Count);
	movl	%r13d,%edx
	movq	%r12,%rsi
	movq	%rbx,%rdi
	call	*TC_$IMGHIPAR_$$_HIPARALLEL
# [325] Exit;
	jmp	.Lj179
.Lj184:
# [327] for I := 0 to Count - 1 do Proc(Ctx, I);
	subl	$1,%r13d
	testl	%r13d,%r13d
	jnge	.Lj187
	movl	$-1,%r14d
	.balign 8,0x90
.Lj188:
	addl	$1,%r14d
	movl	%r14d,%esi
	movq	%r12,%rdi
	movq	%rbx,%rax
	call	*%rax
	cmpl	%r14d,%r13d
	jnle	.Lj188
.Lj187:
.Lj179:
# [328] end;
	leaq	8(%rsp),%rsp
	popq	%r14
	popq	%r13
	popq	%r12
	popq	%rbx
	ret
.Lc28:
.Le9:
	.size	IMGHIPAR_$$_HIRUNBANDS$THIBANDPROC$POINTER$LONGINT, .Le9 - IMGHIPAR_$$_HIRUNBANDS$THIBANDPROC$POINTER$LONGINT

.section .text.n_imghipar_$$_hibandcount$longint$int64$$longint
	.balign 16,0x90
.globl	IMGHIPAR_$$_HIBANDCOUNT$LONGINT$INT64$$LONGINT
	.type	IMGHIPAR_$$_HIBANDCOUNT$LONGINT$INT64$$LONGINT,@function
IMGHIPAR_$$_HIBANDCOUNT$LONGINT$INT64$$LONGINT:
.Lc30:
# [331] begin
	pushq	%rbx
	pushq	%r12
	leaq	-8(%rsp),%rsp
.Lc32:
# Var $result located in register r12d
	movl	%edi,%ebx
# Var Rows located in register ebx
# Var Pixels located in register rsi
# [332] if not Assigned(HiParallel) or (Pixels < HiBandMinPixels) or (Rows < 16) then
	cmpq	$0,TC_$IMGHIPAR_$$_HIPARALLEL
	je	.Lj193
	movslq	TC_$IMGHIPAR_$$_HIBANDMINPIXELS,%rax
	cmpq	%rsi,%rax
	jg	.Lj193
	cmpl	$16,%ebx
	jnl	.Lj196
.Lj193:
# [334] Result := 1;
	movl	$1,%r12d
# [335] Exit;
	jmp	.Lj191
.Lj196:
# [338] Result := WorkerCount * 4;
	call	IMGHIPAR_$$_WORKERCOUNT$$LONGINT
	shll	$2,%eax
	movl	%eax,%r12d
# [339] if Result > Rows div 8 then Result := Rows div 8;
	movslq	%ebx,%rax
	movq	%rax,%rdx
	sarq	$63,%rdx
	andq	$7,%rdx
	addq	%rdx,%rax
	sarq	$3,%rax
	movslq	%r12d,%rdx
	cmpq	%rdx,%rax
	jnl	.Lj198
	movslq	%ebx,%rbx
	movq	%rbx,%rax
	sarq	$63,%rax
	andq	$7,%rax
	addq	%rax,%rbx
	sarq	$3,%rbx
	movl	%ebx,%r12d
.Lj198:
# [340] if Result < 1 then Result := 1;
	cmpl	$1,%r12d
	jnl	.Lj200
	movl	$1,%r12d
.Lj200:
.Lj191:
# [341] end;
	movl	%r12d,%eax
	leaq	8(%rsp),%rsp
	popq	%r12
	popq	%rbx
	ret
.Lc31:
.Le10:
	.size	IMGHIPAR_$$_HIBANDCOUNT$LONGINT$INT64$$LONGINT, .Le10 - IMGHIPAR_$$_HIBANDCOUNT$LONGINT$INT64$$LONGINT

.section .text.n_imghipar_$$_hiparallelinstall$longint
	.balign 16,0x90
.globl	IMGHIPAR_$$_HIPARALLELINSTALL$LONGINT
	.type	IMGHIPAR_$$_HIPARALLELINSTALL$LONGINT,@function
IMGHIPAR_$$_HIPARALLELINSTALL$LONGINT:
.Lc33:
# [344] begin
	leaq	-8(%rsp),%rsp
.Lc35:
	movl	%edi,%eax
# Var Threads located in register eax
# Var Threads located in register eax
# [345] HiParallelThreads := Threads;
	movl	%eax,TC_$IMGHIPAR_$$_HIPARALLELTHREADS
# [346] if (Threads = 1) or ((Threads <= 0) and (HiCpuCount <= 1)) then HiParallel := nil
	cmpl	$1,%eax
	je	.Lj203
	testl	%eax,%eax
	jnle	.Lj205
	call	IMGHIPAR_$$_HICPUCOUNT$$LONGINT
	cmpl	$1,%eax
	jnle	.Lj205
.Lj203:
	movq	$0,TC_$IMGHIPAR_$$_HIPARALLEL
	jmp	.Lj209
.Lj205:
# [347] else HiParallel := HiThreadRunner;
	movq	$IMGHIPAR_$$_HITHREADRUNNER$THIBANDPROC$POINTER$LONGINT,%rax
	movq	%rax,TC_$IMGHIPAR_$$_HIPARALLEL
.Lj209:
# [348] end;
	leaq	8(%rsp),%rsp
	ret
.Lc34:
.Le11:
	.size	IMGHIPAR_$$_HIPARALLELINSTALL$LONGINT, .Le11 - IMGHIPAR_$$_HIPARALLELINSTALL$LONGINT

.section .text.n_imghipar_$$_hithreadrunner$thibandproc$pointer$longint
	.balign 16,0x90
.globl	IMGHIPAR_$$_HITHREADRUNNER$THIBANDPROC$POINTER$LONGINT
	.type	IMGHIPAR_$$_HITHREADRUNNER$THIBANDPROC$POINTER$LONGINT,@function
IMGHIPAR_$$_HITHREADRUNNER$THIBANDPROC$POINTER$LONGINT:
.Lc36:
# Temps allocated between rbp-368 and rbp-64
# [356] begin
	pushq	%rbp
.Lc38:
.Lc39:
	movq	%rsp,%rbp
.Lc40:
	leaq	-368(%rsp),%rsp
	movq	%rbx,-368(%rbp)
# Var Proc located at rbp-8, size=OS_64
# Var Ctx located at rbp-16, size=OS_64
# Var Count located at rbp-24, size=OS_S32
# Var N located at rbp-28, size=OS_S32
# Var I located at rbp-32, size=OS_S32
# Var J located at rbp-36, size=OS_S32
# Var Th located at rbp-48, size=OS_64
# Var Err located at rbp-56, size=OS_64
# Var EC located at rbp-64, size=OS_64
	movq	%rdi,-8(%rbp)
	movq	%rsi,-16(%rbp)
	movl	%edx,-24(%rbp)
	movq	$0,-48(%rbp)
	movq	$0,-56(%rbp)
	leaq	-88(%rbp),%rdx
	leaq	-152(%rbp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,-160(%rbp)
	testl	%eax,%eax
	jne	.Lj213
# [357] if Count <= 0 then Exit;
	cmpl	$0,-24(%rbp)
	jle	.Lj213
# [358] N := WorkerCount;
	call	IMGHIPAR_$$_WORKERCOUNT$$LONGINT
	movl	%eax,-28(%rbp)
# [359] if N > Count then N := Count;
	cmpl	-24(%rbp),%eax
	jng	.Lj217
	movl	-24(%rbp),%eax
	movl	%eax,-28(%rbp)
.Lj217:
# [360] if (N > 1) and not HiThreadSupport then N := 1;
	cmpl	$1,-28(%rbp)
	jng	.Lj219
	call	IMGHIPAR_$$_HITHREADSUPPORT$$BOOLEAN
	testb	%al,%al
	jne	.Lj219
	movl	$1,-28(%rbp)
.Lj219:
# [361] if N <= 1 then
	cmpl	$1,-28(%rbp)
	jnle	.Lj222
# [363] for I := 0 to Count - 1 do Proc(Ctx, I);
	movl	-24(%rbp),%eax
	leal	-1(%eax),%ebx
	testl	%ebx,%ebx
	jnge	.Lj213
	movl	$-1,-32(%rbp)
	.balign 8,0x90
.Lj225:
	movl	-32(%rbp),%eax
	addl	$1,%eax
	movl	%eax,-32(%rbp)
	movl	%eax,%esi
	movq	-16(%rbp),%rdi
	call	*-8(%rbp)
	cmpl	-32(%rbp),%ebx
	jnle	.Lj225
# [364] Exit;
	jmp	.Lj213
.Lj222:
# [366] SetLength(Th, N);
	movslq	-28(%rbp),%rax
	movq	%rax,-168(%rbp)
	movq	$INIT_$IMGHIPAR_$$_def0000002F,%rsi
	leaq	-168(%rbp),%rcx
	leaq	-48(%rbp),%rdi
	movl	$1,%edx
	call	fpc_dynarray_setlength
# [367] for I := 1 to N - 1 do
	movl	-28(%rbp),%eax
	leal	-1(%eax),%ebx
	cmpl	$1,%ebx
	jnge	.Lj229
	movl	$0,-32(%rbp)
	.balign 8,0x90
.Lj230:
	addl	$1,-32(%rbp)
# [369] Th[I] := THiBandThread.Create(True);
	movl	$4194304,%ecx
	movb	$1,%dl
	movl	$1,%esi
	movq	$VMT_$IMGHIPAR_$$_THIBANDTHREAD,%rdi
	call	CLASSES$_$TTHREAD_$__$$_CREATE$BOOLEAN$QWORD$$TTHREAD
	movq	-48(%rbp),%rdx
	movslq	-32(%rbp),%rcx
	movq	%rax,(%rdx,%rcx,8)
# [370] Th[I].Proc := Proc;
	movq	-48(%rbp),%rax
	movslq	-32(%rbp),%rdx
	movq	(%rax,%rdx,8),%rdx
	movq	-8(%rbp),%rax
	movq	%rax,104(%rdx)
# [371] Th[I].Ctx := Ctx;
	movq	-48(%rbp),%rdx
	movslq	-32(%rbp),%rax
	movq	(%rdx,%rax,8),%rax
	movq	-16(%rbp),%rdx
	movq	%rdx,112(%rax)
# [372] Th[I].First := I;
	movq	-48(%rbp),%rcx
	movl	-32(%rbp),%edx
	movslq	%edx,%rax
	movq	(%rcx,%rax,8),%rax
	movl	%edx,120(%rax)
# [373] Th[I].Step := N;
	movq	-48(%rbp),%rdx
	movslq	-32(%rbp),%rax
	movq	(%rdx,%rax,8),%rax
	movl	-28(%rbp),%edx
	movl	%edx,124(%rax)
# [374] Th[I].Count := Count;
	movq	-48(%rbp),%rdx
	movslq	-32(%rbp),%rax
	movq	(%rdx,%rax,8),%rax
	movl	-24(%rbp),%edx
	movl	%edx,128(%rax)
# [375] Th[I].FreeOnTerminate := False;
	movq	-48(%rbp),%rdx
	movslq	-32(%rbp),%rax
	movq	(%rdx,%rax,8),%rax
	movb	$0,17(%rax)
# [376] Th[I].Start;
	movq	-48(%rbp),%rdx
	movslq	-32(%rbp),%rax
	movq	(%rdx,%rax,8),%rdi
	call	CLASSES$_$TTHREAD_$__$$_START
	cmpl	-32(%rbp),%ebx
	jnle	.Lj230
.Lj229:
# [378] Err := '';
	leaq	-56(%rbp),%rdi
	xorl	%esi,%esi
	call	fpc_ansistr_assign
# [379] EC := nil;
	movq	$0,-64(%rbp)
# [380] try
	leaq	-192(%rbp),%rdx
	leaq	-256(%rbp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,-168(%rbp)
	testl	%eax,%eax
	jne	.Lj237
# [381] J := 0;
	movl	$0,-36(%rbp)
# [382] while J < Count do
	jmp	.Lj239
	.balign 8,0x90
.Lj238:
# [384] Proc(Ctx, J);
	movl	-36(%rbp),%esi
	movq	-16(%rbp),%rdi
	call	*-8(%rbp)
# [385] Inc(J, N);
	movl	-28(%rbp),%eax
	addl	%eax,-36(%rbp)
.Lj239:
	movl	-36(%rbp),%eax
	cmpl	-24(%rbp),%eax
	jl	.Lj238
.Lj237:
	call	fpc_popaddrstack
	movq	-168(%rbp),%rax
	testq	%rax,%rax
	je	.Lj235
# [392] end;
	movq	$VMT_$SYSUTILS_$$_EXCEPTION,%rdi
	call	fpc_catches
	testq	%rax,%rax
	je	.Lj241
	movq	%rax,-264(%rbp)
	leaq	-288(%rbp),%rdx
	leaq	-352(%rbp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,-360(%rbp)
	testl	%eax,%eax
	jne	.Lj242
# [390] Err := E.Message;
	movq	-264(%rbp),%rax
	movq	8(%rax),%rsi
	leaq	-56(%rbp),%rdi
	call	fpc_ansistr_assign
# [391] EC := ExceptClass(E.ClassType);
	movq	-264(%rbp),%rax
	movq	(%rax),%rax
	movq	%rax,-64(%rbp)
.Lj242:
	call	fpc_popaddrstack
	movq	-360(%rbp),%rax
	testq	%rax,%rax
	je	.Lj244
	call	fpc_raise_nested
.Lj244:
	call	fpc_doneexception
	jmp	.Lj235
.Lj241:
	call	fpc_reraise
.Lj235:
# [396] for I := 1 to N - 1 do
	movl	-28(%rbp),%eax
	leal	-1(%eax),%ebx
	cmpl	$1,%ebx
	jnge	.Lj246
	movl	$0,-32(%rbp)
	.balign 8,0x90
.Lj247:
	addl	$1,-32(%rbp)
# [398] J := 0;
	movl	$0,-36(%rbp)
# [399] while not Th[I].Finished do
	jmp	.Lj251
	.balign 8,0x90
.Lj250:
# [401] if J < 2000 then Sleep(0) else Sleep(1);
	cmpl	$2000,-36(%rbp)
	jnl	.Lj254
	xorl	%edi,%edi
	call	SYSUTILS_$$_SLEEP$LONGWORD
	jmp	.Lj255
.Lj254:
	movl	$1,%edi
	call	SYSUTILS_$$_SLEEP$LONGWORD
.Lj255:
# [402] Inc(J);
	addl	$1,-36(%rbp)
.Lj251:
	movq	-48(%rbp),%rax
	movslq	-32(%rbp),%rdx
	movq	(%rax,%rdx,8),%rax
	cmpb	$0,18(%rax)
	je	.Lj250
# [404] if (EC = nil) and (Th[I].ErrClass <> nil) then
	cmpq	$0,-64(%rbp)
	jne	.Lj257
	movq	-48(%rbp),%rax
	movslq	-32(%rbp),%rdx
	movq	(%rax,%rdx,8),%rax
	cmpq	$0,144(%rax)
	je	.Lj257
# [406] Err := Th[I].Err;
	movq	-48(%rbp),%rax
	movslq	-32(%rbp),%rdx
	movq	(%rax,%rdx,8),%rax
	movq	136(%rax),%rsi
	leaq	-56(%rbp),%rdi
	call	fpc_ansistr_assign
# [407] EC := Th[I].ErrClass;
	movq	-48(%rbp),%rax
	movslq	-32(%rbp),%rdx
	movq	(%rax,%rdx,8),%rax
	movq	144(%rax),%rax
	movq	%rax,-64(%rbp)
.Lj257:
# [409] Th[I].Free;
	movq	-48(%rbp),%rax
	movslq	-32(%rbp),%rdx
	movq	(%rax,%rdx,8),%rdi
	call	SYSTEM$_$TOBJECT_$__$$_FREE
	cmpl	-32(%rbp),%ebx
	jnle	.Lj247
.Lj246:
# [411] if EC <> nil then
	cmpq	$0,-64(%rbp)
	je	.Lj260
# [413] if EC.InheritsFrom(EOutOfMemory) then raise EOutOfMemory.Create(Err);
	movq	-64(%rbp),%rdi
	movq	$VMT_$SYSUTILS_$$_EOUTOFMEMORY,%rsi
	call	SYSTEM$_$TOBJECT_$__$$_INHERITSFROM$TCLASS$$BOOLEAN
	testb	%al,%al
	je	.Lj262
.Lj263:
	movq	-56(%rbp),%rdx
	movl	$1,%esi
	movq	$VMT_$SYSUTILS_$$_EOUTOFMEMORY,%rdi
	call	SYSUTILS$_$EXCEPTION_$__$$_CREATE$ANSISTRING$$EXCEPTION
	movq	%rax,%rdi
	movq	$.Lj263,%rsi
	movq	%rbp,%rdx
	call	fpc_raiseexception
.Lj262:
.Lj264:
# [414] raise Exception.Create(Err);
	movq	-56(%rbp),%rdx
	movl	$1,%esi
	movq	$VMT_$SYSUTILS_$$_EXCEPTION,%rdi
	call	SYSUTILS$_$EXCEPTION_$__$$_CREATE$ANSISTRING$$EXCEPTION
	movq	%rax,%rdi
	movq	$.Lj264,%rsi
	movq	%rbp,%rdx
	call	fpc_raiseexception
.Lj260:
.Lj213:
	call	fpc_popaddrstack
# [416] end;
	movq	$INIT_$IMGHIPAR_$$_def0000002F,%rsi
	leaq	-48(%rbp),%rdi
	call	fpc_finalize
	leaq	-56(%rbp),%rdi
	call	fpc_ansistr_decr_ref
	movq	-160(%rbp),%rax
	testq	%rax,%rax
	je	.Lj212
	call	fpc_reraise
.Lj212:
	movq	-368(%rbp),%rbx
	movq	%rbp,%rsp
	popq	%rbp
	ret
.Lc37:
.Le12:
	.size	IMGHIPAR_$$_HITHREADRUNNER$THIBANDPROC$POINTER$LONGINT, .Le12 - IMGHIPAR_$$_HITHREADRUNNER$THIBANDPROC$POINTER$LONGINT

.section .text.n_imghipar_$$_installfromenvironment
	.balign 16,0x90
	.type	IMGHIPAR_$$_INSTALLFROMENVIRONMENT,@function
IMGHIPAR_$$_INSTALLFROMENVIRONMENT:
.Lc41:
# Temps allocated between rsp+8 and rsp+112
# [422] begin
	leaq	-120(%rsp),%rsp
.Lc43:
# Var S located at rsp+0, size=OS_64
# Var N located in register eax
	movq	$0,(%rsp)
	movq	$0,104(%rsp)
	leaq	8(%rsp),%rdx
	leaq	32(%rsp),%rsi
	movl	$1,%edi
	call	fpc_pushexceptaddr
	movq	%rax,%rdi
	call	fpc_setjmp
	movslq	%eax,%rdx
	movq	%rdx,96(%rsp)
	testl	%eax,%eax
	jne	.Lj268
# [423] S := Trim(GetEnvironmentVariable('FMXPAINT_THREADS'));
	movq	$.Ld11,%rsi
	leaq	104(%rsp),%rdi
	call	SYSUTILS_$$_GETENVIRONMENTVARIABLE$ANSISTRING$$ANSISTRING
	movq	104(%rsp),%rsi
	movq	%rsp,%rdi
	call	SYSUTILS_$$_TRIM$ANSISTRING$$ANSISTRING
# [424] if S = '' then Exit;
	cmpq	$0,(%rsp)
	je	.Lj268
# [425] N := StrToIntDef(S, -1);
	movq	(%rsp),%rdi
	movl	$-1,%esi
	call	SYSUTILS_$$_STRTOINTDEF$ANSISTRING$LONGINT$$LONGINT
# [426] if N >= 0 then HiParallelInstall(N);
	testl	%eax,%eax
	jnge	.Lj272
	movl	%eax,%edi
	call	IMGHIPAR_$$_HIPARALLELINSTALL$LONGINT
.Lj272:
.Lj268:
	call	fpc_popaddrstack
# [427] end;
	leaq	104(%rsp),%rdi
	call	fpc_ansistr_decr_ref
	movq	%rsp,%rdi
	call	fpc_ansistr_decr_ref
	movq	96(%rsp),%rax
	testq	%rax,%rax
	je	.Lj267
	call	fpc_reraise
.Lj267:
	leaq	120(%rsp),%rsp
	ret
.Lc42:
.Le13:
	.size	IMGHIPAR_$$_INSTALLFROMENVIRONMENT, .Le13 - IMGHIPAR_$$_INSTALLFROMENVIRONMENT

.section .text.n_imghipar_$$_init$
	.balign 16,0x90
.globl	INIT$_$IMGHIPAR
	.type	INIT$_$IMGHIPAR,@function
INIT$_$IMGHIPAR:
.globl	IMGHIPAR_$$_init$
	.type	IMGHIPAR_$$_init$,@function
IMGHIPAR_$$_init$:
.Lc44:
# [429] initialization
	leaq	-8(%rsp),%rsp
.Lc46:
# [430] InstallFromEnvironment;
	call	IMGHIPAR_$$_INSTALLFROMENVIRONMENT
# [431] end.
	leaq	8(%rsp),%rsp
	ret
.Lc45:
.Le14:
	.size	IMGHIPAR_$$_init$, .Le14 - IMGHIPAR_$$_init$
# End asmlist al_procedures
# Begin asmlist al_globals

.section .data.n_VMT_$IMGHIPAR_$$_THIBANDTHREAD
	.balign 8
.globl	VMT_$IMGHIPAR_$$_THIBANDTHREAD
	.type	VMT_$IMGHIPAR_$$_THIBANDTHREAD,@object
VMT_$IMGHIPAR_$$_THIBANDTHREAD:
	.quad	152,-152
	.quad	VMT_$CLASSES_$$_TTHREAD$indirect
	.quad	.Ld12
	.quad	0,0,0
	.quad	RTTI_$IMGHIPAR_$$_THIBANDTHREAD
	.quad	INIT_$IMGHIPAR_$$_THIBANDTHREAD
	.quad	0,0,0
	.quad	CLASSES$_$TTHREAD_$__$$_DESTROY
	.quad	SYSTEM$_$TOBJECT_$__$$_NEWINSTANCE$$TOBJECT
	.quad	SYSTEM$_$TOBJECT_$__$$_FREEINSTANCE
	.quad	SYSTEM$_$TOBJECT_$__$$_SAFECALLEXCEPTION$TOBJECT$POINTER$$HRESULT
	.quad	FPC_EMPTYMETHOD
	.quad	CLASSES$_$TTHREAD_$__$$_AFTERCONSTRUCTION
	.quad	FPC_EMPTYMETHOD
	.quad	FPC_EMPTYMETHOD
	.quad	SYSTEM$_$TOBJECT_$__$$_DISPATCH$formal
	.quad	SYSTEM$_$TOBJECT_$__$$_DISPATCHSTR$formal
	.quad	SYSTEM$_$TOBJECT_$__$$_EQUALS$TOBJECT$$BOOLEAN
	.quad	SYSTEM$_$TOBJECT_$__$$_GETHASHCODE$$INT64
	.quad	SYSTEM$_$TOBJECT_$__$$_TOSTRING$$ANSISTRING
	.quad	CLASSES$_$TTHREAD_$__$$_DOTERMINATE
	.quad	FPC_EMPTYMETHOD
	.quad	IMGHIPAR$_$THIBANDTHREAD_$__$$_EXECUTE
	.quad	0
.Le15:
	.size	VMT_$IMGHIPAR_$$_THIBANDTHREAD, .Le15 - VMT_$IMGHIPAR_$$_THIBANDTHREAD
# End asmlist al_globals
# Begin asmlist al_const

.section .data.n_VMT_$IMGHIPAR_$$_THIBANDTHREAD
	.balign 8
.Ld12:
	.byte	13
	.ascii	"THiBandThread"
.Le16:
	.size	.Ld12, .Le16 - .Ld12
# End asmlist al_const
# Begin asmlist al_typedconsts

.section .data.n_TC_$IMGHIPAR_$$_HIPARALLEL
	.balign 8
.globl	TC_$IMGHIPAR_$$_HIPARALLEL
	.type	TC_$IMGHIPAR_$$_HIPARALLEL,@object
TC_$IMGHIPAR_$$_HIPARALLEL:
	.quad	0
# [53] HiParallelThreads: Integer = 0;
.Le17:
	.size	TC_$IMGHIPAR_$$_HIPARALLEL, .Le17 - TC_$IMGHIPAR_$$_HIPARALLEL

.section .data.n_TC_$IMGHIPAR_$$_HIPARALLELTHREADS
	.balign 4
.globl	TC_$IMGHIPAR_$$_HIPARALLELTHREADS
	.type	TC_$IMGHIPAR_$$_HIPARALLELTHREADS,@object
TC_$IMGHIPAR_$$_HIPARALLELTHREADS:
	.long	0
# [55] HiBandMinPixels: Integer = 65536;
.Le18:
	.size	TC_$IMGHIPAR_$$_HIPARALLELTHREADS, .Le18 - TC_$IMGHIPAR_$$_HIPARALLELTHREADS

.section .data.n_TC_$IMGHIPAR_$$_HIBANDMINPIXELS
	.balign 4
.globl	TC_$IMGHIPAR_$$_HIBANDMINPIXELS
	.type	TC_$IMGHIPAR_$$_HIBANDMINPIXELS,@object
TC_$IMGHIPAR_$$_HIBANDMINPIXELS:
	.long	65536
# [58] procedure HiRunBands(Proc: THiBandProc; Ctx: Pointer; Count: Integer);
.Le19:
	.size	TC_$IMGHIPAR_$$_HIBANDMINPIXELS, .Le19 - TC_$IMGHIPAR_$$_HIBANDMINPIXELS

.section .data.n_TC_$IMGHIPAR_$$_CPUCOUNTCACHE
	.balign 4
	.type	TC_$IMGHIPAR_$$_CPUCOUNTCACHE,@object
TC_$IMGHIPAR_$$_CPUCOUNTCACHE:
	.long	0
# [85] function ReadSmallFile(const FileName: string): AnsiString;
.Le20:
	.size	TC_$IMGHIPAR_$$_CPUCOUNTCACHE, .Le20 - TC_$IMGHIPAR_$$_CPUCOUNTCACHE

.section .rodata.n_.Ld1
	.balign 8
.Ld1$strlab:
	.short	0,1
	.long	0
	.quad	-1,1
.Ld1:
	.ascii	"\012\000"
.Le21:
	.size	.Ld1$strlab, .Le21 - .Ld1$strlab

.section .rodata.n_.Ld2
	.balign 8
.Ld2$strlab:
	.short	0,1
	.long	0
	.quad	-1,22
.Ld2:
	.ascii	"/sys/fs/cgroup/cpu.max\000"
.Le22:
	.size	.Ld2$strlab, .Le22 - .Ld2$strlab

.section .rodata.n_.Ld3
	.balign 8
.Ld3$strlab:
	.short	0,1
	.long	0
	.quad	-1,3
.Ld3:
	.ascii	"max\000"
.Le23:
	.size	.Ld3$strlab, .Le23 - .Ld3$strlab

.section .rodata.n_.Ld4
	.balign 8
.Ld4$strlab:
	.short	0,1
	.long	0
	.quad	-1,35
.Ld4:
	.ascii	"/sys/fs/cgroup/cpu/cpu.cfs_quota_us\000"
.Le24:
	.size	.Ld4$strlab, .Le24 - .Ld4$strlab

.section .rodata.n_.Ld5
	.balign 8
.Ld5$strlab:
	.short	0,1
	.long	0
	.quad	-1,36
.Ld5:
	.ascii	"/sys/fs/cgroup/cpu/cpu.cfs_period_us\000"
.Le25:
	.size	.Ld5$strlab, .Le25 - .Ld5$strlab

.section .rodata.n_.Ld6
	.balign 8
.Ld6$strlab:
	.short	0,1
	.long	0
	.quad	-1,17
.Ld6:
	.ascii	"/proc/self/status\000"
.Le26:
	.size	.Ld6$strlab, .Le26 - .Ld6$strlab

.section .rodata.n_.Ld7
	.balign 8
.Ld7$strlab:
	.short	0,1
	.long	0
	.quad	-1,17
.Ld7:
	.ascii	"Cpus_allowed_list\000"
.Le27:
	.size	.Ld7$strlab, .Le27 - .Ld7$strlab

.section .rodata.n_.Ld8
	.balign 8
.Ld8$strlab:
	.short	0,1
	.long	0
	.quad	-1,30
.Ld8:
	.ascii	"/sys/devices/system/cpu/online\000"
.Le28:
	.size	.Ld8$strlab, .Le28 - .Ld8$strlab

.section .rodata.n_.Ld9
	.balign 8
.Ld9$strlab:
	.short	0,1
	.long	0
	.quad	-1,13
.Ld9:
	.ascii	"/proc/cpuinfo\000"
.Le29:
	.size	.Ld9$strlab, .Le29 - .Ld9$strlab

.section .rodata.n_.Ld10
	.balign 8
.Ld10$strlab:
	.short	0,1
	.long	0
	.quad	-1,10
.Ld10:
	.ascii	"\012processor\000"
.Le30:
	.size	.Ld10$strlab, .Le30 - .Ld10$strlab

.section .rodata.n_.Ld11
	.balign 8
.Ld11$strlab:
	.short	0,1
	.long	0
	.quad	-1,16
.Ld11:
	.ascii	"FMXPAINT_THREADS\000"
.Le31:
	.size	.Ld11$strlab, .Le31 - .Ld11$strlab
# End asmlist al_typedconsts
# Begin asmlist al_rtti

.section .data.n_RTTI_$IMGHIPAR_$$_THIBANDPROC
	.balign 8
.globl	RTTI_$IMGHIPAR_$$_THIBANDPROC
	.type	RTTI_$IMGHIPAR_$$_THIBANDPROC,@object
RTTI_$IMGHIPAR_$$_THIBANDPROC:
	.byte	23,11
# [432] 
	.ascii	"THiBandProc"
	.byte	0,0
	.quad	0
	.byte	2
	.short	0
	.quad	RTTI_$SYSTEM_$$_POINTER$indirect
	.byte	3
	.ascii	"Ctx"
	.short	0
	.quad	RTTI_$SYSTEM_$$_LONGINT$indirect
	.byte	4
	.ascii	"Band"
.Le32:
	.size	RTTI_$IMGHIPAR_$$_THIBANDPROC, .Le32 - RTTI_$IMGHIPAR_$$_THIBANDPROC

.section .data.n_RTTI_$IMGHIPAR_$$_THIPARALLELPROC
	.balign 8
.globl	RTTI_$IMGHIPAR_$$_THIPARALLELPROC
	.type	RTTI_$IMGHIPAR_$$_THIPARALLELPROC,@object
RTTI_$IMGHIPAR_$$_THIPARALLELPROC:
	.byte	23,15
	.ascii	"THiParallelProc"
	.byte	0,0
	.quad	0
	.byte	3
	.short	0
	.quad	RTTI_$IMGHIPAR_$$_THIBANDPROC$indirect
	.byte	4
	.ascii	"Proc"
	.short	0
	.quad	RTTI_$SYSTEM_$$_POINTER$indirect
	.byte	3
	.ascii	"Ctx"
	.short	0
	.quad	RTTI_$SYSTEM_$$_LONGINT$indirect
	.byte	5
	.ascii	"Count"
.Le33:
	.size	RTTI_$IMGHIPAR_$$_THIPARALLELPROC, .Le33 - RTTI_$IMGHIPAR_$$_THIPARALLELPROC

.section .data.n_INIT_$IMGHIPAR_$$_THIBANDTHREAD
	.balign 8
.globl	INIT_$IMGHIPAR_$$_THIBANDTHREAD
	.type	INIT_$IMGHIPAR_$$_THIBANDTHREAD,@object
INIT_$IMGHIPAR_$$_THIBANDTHREAD:
	.byte	15,13
	.ascii	"THiBandThread"
	.quad	0
	.long	8
	.quad	0,0
	.long	1
	.quad	RTTI_$SYSTEM_$$_ANSISTRING$indirect
	.quad	136
.Le34:
	.size	INIT_$IMGHIPAR_$$_THIBANDTHREAD, .Le34 - INIT_$IMGHIPAR_$$_THIBANDTHREAD

.section .data.n_INIT_$IMGHIPAR_$$_def0000002F
	.balign 8
.globl	INIT_$IMGHIPAR_$$_def0000002F
	.type	INIT_$IMGHIPAR_$$_def0000002F,@object
INIT_$IMGHIPAR_$$_def0000002F:
	.byte	21,0
	.quad	8
	.quad	INIT_$IMGHIPAR_$$_THIBANDTHREAD$indirect
	.long	-1
	.quad	0
	.byte	8
	.ascii	"ImgHiPar"
.Le35:
	.size	INIT_$IMGHIPAR_$$_def0000002F, .Le35 - INIT_$IMGHIPAR_$$_def0000002F

.section .data.n_RTTI_$IMGHIPAR_$$_THIBANDTHREAD
	.balign 8
.globl	RTTI_$IMGHIPAR_$$_THIBANDTHREAD
	.type	RTTI_$IMGHIPAR_$$_THIBANDTHREAD,@object
RTTI_$IMGHIPAR_$$_THIBANDTHREAD:
	.byte	15,13
	.ascii	"THiBandThread"
	.quad	VMT_$IMGHIPAR_$$_THIBANDTHREAD
	.quad	RTTI_$CLASSES_$$_TTHREAD$indirect
	.short	0
	.byte	8
	.ascii	"ImgHiPar"
	.short	0
.Le36:
	.size	RTTI_$IMGHIPAR_$$_THIBANDTHREAD, .Le36 - RTTI_$IMGHIPAR_$$_THIBANDTHREAD
# End asmlist al_rtti
# Begin asmlist al_indirectglobals

.section .data.n_VMT_$IMGHIPAR_$$_THIBANDTHREAD
	.balign 8
.globl	VMT_$IMGHIPAR_$$_THIBANDTHREAD$indirect
	.type	VMT_$IMGHIPAR_$$_THIBANDTHREAD$indirect,@object
VMT_$IMGHIPAR_$$_THIBANDTHREAD$indirect:
	.quad	VMT_$IMGHIPAR_$$_THIBANDTHREAD
.Le37:
	.size	VMT_$IMGHIPAR_$$_THIBANDTHREAD$indirect, .Le37 - VMT_$IMGHIPAR_$$_THIBANDTHREAD$indirect

.section .data.n_RTTI_$IMGHIPAR_$$_THIBANDPROC
	.balign 8
.globl	RTTI_$IMGHIPAR_$$_THIBANDPROC$indirect
	.type	RTTI_$IMGHIPAR_$$_THIBANDPROC$indirect,@object
RTTI_$IMGHIPAR_$$_THIBANDPROC$indirect:
	.quad	RTTI_$IMGHIPAR_$$_THIBANDPROC
.Le38:
	.size	RTTI_$IMGHIPAR_$$_THIBANDPROC$indirect, .Le38 - RTTI_$IMGHIPAR_$$_THIBANDPROC$indirect

.section .data.n_RTTI_$IMGHIPAR_$$_THIPARALLELPROC
	.balign 8
.globl	RTTI_$IMGHIPAR_$$_THIPARALLELPROC$indirect
	.type	RTTI_$IMGHIPAR_$$_THIPARALLELPROC$indirect,@object
RTTI_$IMGHIPAR_$$_THIPARALLELPROC$indirect:
	.quad	RTTI_$IMGHIPAR_$$_THIPARALLELPROC
.Le39:
	.size	RTTI_$IMGHIPAR_$$_THIPARALLELPROC$indirect, .Le39 - RTTI_$IMGHIPAR_$$_THIPARALLELPROC$indirect

.section .data.n_INIT_$IMGHIPAR_$$_THIBANDTHREAD
	.balign 8
.globl	INIT_$IMGHIPAR_$$_THIBANDTHREAD$indirect
	.type	INIT_$IMGHIPAR_$$_THIBANDTHREAD$indirect,@object
INIT_$IMGHIPAR_$$_THIBANDTHREAD$indirect:
	.quad	INIT_$IMGHIPAR_$$_THIBANDTHREAD
.Le40:
	.size	INIT_$IMGHIPAR_$$_THIBANDTHREAD$indirect, .Le40 - INIT_$IMGHIPAR_$$_THIBANDTHREAD$indirect

.section .data.n_INIT_$IMGHIPAR_$$_def0000002F
	.balign 8
.globl	INIT_$IMGHIPAR_$$_def0000002F$indirect
	.type	INIT_$IMGHIPAR_$$_def0000002F$indirect,@object
INIT_$IMGHIPAR_$$_def0000002F$indirect:
	.quad	INIT_$IMGHIPAR_$$_def0000002F
.Le41:
	.size	INIT_$IMGHIPAR_$$_def0000002F$indirect, .Le41 - INIT_$IMGHIPAR_$$_def0000002F$indirect

.section .data.n_RTTI_$IMGHIPAR_$$_THIBANDTHREAD
	.balign 8
.globl	RTTI_$IMGHIPAR_$$_THIBANDTHREAD$indirect
	.type	RTTI_$IMGHIPAR_$$_THIBANDTHREAD$indirect,@object
RTTI_$IMGHIPAR_$$_THIBANDTHREAD$indirect:
	.quad	RTTI_$IMGHIPAR_$$_THIBANDTHREAD
.Le42:
	.size	RTTI_$IMGHIPAR_$$_THIBANDTHREAD$indirect, .Le42 - RTTI_$IMGHIPAR_$$_THIBANDTHREAD$indirect
# End asmlist al_indirectglobals
# Begin asmlist al_dwarf_frame

.section .debug_frame
.Lc47:
	.long	.Lc49-.Lc48
.Lc48:
	.long	-1
	.byte	1
	.byte	0
	.uleb128	1
	.sleb128	-4
	.byte	16
	.byte	12
	.uleb128	7
	.uleb128	8
	.byte	5
	.uleb128	16
	.uleb128	2
	.balign 4,0
.Lc49:
	.long	.Lc51-.Lc50
.Lc50:
	.quad	.Lc47
	.quad	.Lc1
	.quad	.Lc2-.Lc1
	.byte	4
	.long	.Lc3-.Lc1
	.byte	14
	.uleb128	4336
	.balign 4,0
.Lc51:
	.long	.Lc53-.Lc52
.Lc52:
	.quad	.Lc47
	.quad	.Lc4
	.quad	.Lc5-.Lc4
	.balign 4,0
.Lc53:
	.long	.Lc55-.Lc54
.Lc54:
	.quad	.Lc47
	.quad	.Lc6
	.quad	.Lc7-.Lc6
	.byte	4
	.long	.Lc8-.Lc6
	.byte	14
	.uleb128	128
	.balign 4,0
.Lc55:
	.long	.Lc57-.Lc56
.Lc56:
	.quad	.Lc47
	.quad	.Lc9
	.quad	.Lc10-.Lc9
	.byte	4
	.long	.Lc11-.Lc9
	.byte	14
	.uleb128	128
	.balign 4,0
.Lc57:
	.long	.Lc59-.Lc58
.Lc58:
	.quad	.Lc47
	.quad	.Lc12
	.quad	.Lc13-.Lc12
	.byte	4
	.long	.Lc14-.Lc12
	.byte	14
	.uleb128	136
	.balign 4,0
.Lc59:
	.long	.Lc61-.Lc60
.Lc60:
	.quad	.Lc47
	.quad	.Lc15
	.quad	.Lc16-.Lc15
	.byte	4
	.long	.Lc17-.Lc15
	.byte	14
	.uleb128	296
	.balign 4,0
.Lc61:
	.long	.Lc63-.Lc62
.Lc62:
	.quad	.Lc47
	.quad	.Lc18
	.quad	.Lc19-.Lc18
	.byte	4
	.long	.Lc20-.Lc18
	.byte	14
	.uleb128	8
	.balign 4,0
.Lc63:
	.long	.Lc65-.Lc64
.Lc64:
	.quad	.Lc47
	.quad	.Lc21
	.quad	.Lc22-.Lc21
	.byte	4
	.long	.Lc23-.Lc21
	.byte	14
	.uleb128	224
	.balign 4,0
.Lc65:
	.long	.Lc67-.Lc66
.Lc66:
	.quad	.Lc47
	.quad	.Lc24
	.quad	.Lc25-.Lc24
	.byte	4
	.long	.Lc26-.Lc24
	.byte	14
	.uleb128	8
	.balign 4,0
.Lc67:
	.long	.Lc69-.Lc68
.Lc68:
	.quad	.Lc47
	.quad	.Lc27
	.quad	.Lc28-.Lc27
	.byte	4
	.long	.Lc29-.Lc27
	.byte	14
	.uleb128	16
	.balign 4,0
.Lc69:
	.long	.Lc71-.Lc70
.Lc70:
	.quad	.Lc47
	.quad	.Lc30
	.quad	.Lc31-.Lc30
	.byte	4
	.long	.Lc32-.Lc30
	.byte	14
	.uleb128	16
	.balign 4,0
.Lc71:
	.long	.Lc73-.Lc72
.Lc72:
	.quad	.Lc47
	.quad	.Lc33
	.quad	.Lc34-.Lc33
	.byte	4
	.long	.Lc35-.Lc33
	.byte	14
	.uleb128	16
	.balign 4,0
.Lc73:
	.long	.Lc75-.Lc74
.Lc74:
	.quad	.Lc47
	.quad	.Lc36
	.quad	.Lc37-.Lc36
	.byte	4
	.long	.Lc38-.Lc36
	.byte	14
	.uleb128	16
	.byte	4
	.long	.Lc39-.Lc38
	.byte	5
	.uleb128	6
	.uleb128	4
	.byte	4
	.long	.Lc40-.Lc39
	.byte	13
	.uleb128	6
	.balign 4,0
.Lc75:
	.long	.Lc77-.Lc76
.Lc76:
	.quad	.Lc47
	.quad	.Lc41
	.quad	.Lc42-.Lc41
	.byte	4
	.long	.Lc43-.Lc41
	.byte	14
	.uleb128	128
	.balign 4,0
.Lc77:
	.long	.Lc79-.Lc78
.Lc78:
	.quad	.Lc47
	.quad	.Lc44
	.quad	.Lc45-.Lc44
	.byte	4
	.long	.Lc46-.Lc44
	.byte	14
	.uleb128	16
	.balign 4,0
.Lc79:
# End asmlist al_dwarf_frame
.section .note.GNU-stack,"",%progbits

