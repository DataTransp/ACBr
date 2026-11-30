[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$SvnUrl = "https://svn.code.sf.net/p/acbr/code/trunk2"
$GitRemoteUrl = "https://github.com/DataTransp/ACBr.git"
$Branch = "master"
$LocalDir = ".\"
$PushBatchSize = 200 # Envia para o GitHub a cada 200 revisões para segurança

foreach ($cmd in @("svn", "git")) {
    if (-Not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
        Write-Host "ERRO: O comando '$cmd' nao foi encontrado." -ForegroundColor Red
        exit
    }
}

# 1. Clona ou atualiza o repositório GitHub local
if (-Not (Test-Path "$LocalDir\.git")) {
    Write-Host "Clonando repositorio do GitHub (DataTransp/ACBr)..." -ForegroundColor Cyan
    git clone $GitRemoteUrl $LocalDir
    Set-Location $LocalDir
    git checkout $Branch
} else {
    Set-Location $LocalDir
    Write-Host "Sincronizando branch local $Branch com o GitHub..." -ForegroundColor Cyan
    git pull origin $Branch
}

# 2. Descobre qual foi a última revisão SVN já sincronizada no Git
$LastCommitMsg = git log -1 --pretty=%B
Write-Host "`nUltimo commit encontrado no Git:" -ForegroundColor Yellow
Write-Host $LastCommitMsg -ForegroundColor Gray

$StartRev = 0
if ($LastCommitMsg -match "revision=(\d+)" -or $LastCommitMsg -match "\[SVN r(\d+)\]" -or $LastCommitMsg -match "\br(\d+)\b") {
    $StartRev = [int]$Matches[1]
    Write-Host "`nRevisao base detectada automaticamente: r$StartRev" -ForegroundColor Green
} else {
    $InputRev = Read-Host "`nDigite o numero da revisao SVN correspondente a esse ultimo commit"
    $StartRev = [int]$InputRev
}

# 3. Vincula ao SVN na revisão base caso a pasta .svn ainda não exista
if (-Not (Test-Path ".svn")) {
    Write-Host "Vinculando pasta ao SVN do ACBr na revisao r$StartRev (aguarde)..." -ForegroundColor Cyan
    svn checkout -r $StartRev $SvnUrl . --force
    if (-Not (Select-String -Path ".git\info\exclude" -Pattern "\.svn/" -Quiet -ErrorAction SilentlyContinue)) {
        Add-Content -Path ".git\info\exclude" -Value ".svn/"
    }
}

# 4. Busca no SVN todas as revisões atrasadas até a atual (HEAD)
$HeadRev = [int](svn info $SvnUrl --show-item revision)

if ($HeadRev -le $StartRev) {
    Write-Host "O repositorio ja esta atualizado na ultima revisao (r$HeadRev)." -ForegroundColor Green
    exit
}

$NextRev = $StartRev + 1
$TotalRevs = $HeadRev - $StartRev
Write-Host "Baixando historico de logs do SVN de r$NextRev ate r$HeadRev ($TotalRevs revisoes atrasadas)..." -ForegroundColor Cyan

[xml]$SvnLogXml = svn log -r "${NextRev}:${HeadRev}" --xml $SvnUrl
$Entries = $SvnLogXml.log.logentry

if (-Not $Entries) {
    Write-Host "Nenhuma revisao encontrada nesse intervalo." -ForegroundColor Yellow
    exit
}

# 5. Aplica cada revisão preservando Autor, Data e Mensagem original
$Count = 0
foreach ($Entry in $Entries) {
    $Rev = $Entry.revision
    $Author = if ($Entry.author) { $Entry.author } else { "acbr-svn" }
    $Date = $Entry.date
    $Msg = if ($Entry.msg) { $Entry.msg.Trim() } else { "Sem mensagem de log" }

    Write-Host "[$Rev / $HeadRev] Aplicando commit de $Author..." -ForegroundColor Cyan
    svn update -r $Rev --accept theirs-full | Out-Null

    if (git status --porcelain) {
        git add -A

        $env:GIT_AUTHOR_NAME = $Author
        $env:GIT_AUTHOR_EMAIL = "$Author@acbr.svn"
        $env:GIT_AUTHOR_DATE = $Date
        $env:GIT_COMMITTER_NAME = $Author
        $env:GIT_COMMITTER_EMAIL = "$Author@acbr.svn"
        $env:GIT_COMMITTER_DATE = $Date

        $FullMessage = "$Msg`n`n[SVN r$Rev]"
        git commit -m $FullMessage | Out-Null

        Remove-Item Env:\GIT_AUTHOR_NAME, Env:\GIT_AUTHOR_EMAIL, Env:\GIT_AUTHOR_DATE, Env:\GIT_COMMITTER_NAME, Env:\GIT_COMMITTER_EMAIL, Env:\GIT_COMMITTER_DATE
        $Count++
    }

    # Faz push parcial a cada 200 commits para não perder progresso
    if ($Count -gt 0 -and ($Count % $PushBatchSize -eq 0)) {
        Write-Host "Enviando lote de $PushBatchSize commits para o GitHub..." -ForegroundColor Yellow
        git push origin $Branch
    }
}

# 6. Envia os commits restantes para o GitHub
Write-Host "Enviando commits finais para o GitHub..." -ForegroundColor Cyan
git push origin $Branch
Write-Host "Sincronizacao completa! Repositorio atualizado ate r$HeadRev." -ForegroundColor Green
