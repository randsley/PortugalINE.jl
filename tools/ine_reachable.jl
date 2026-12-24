# Can this machine reach INE at all? Shared by tools/check_api.jl and the live
# tests, so that "INE did not answer" is never reported as "INE's API changed".
#
# INE blocks some addresses, among them some of GitHub's shared runners: the
# connection times out before a request is sent, or the answer is HTTP 403
# (docs/src/ine_api.md, "Load and throttling"). Neither says anything about the
# API. Any other HTTP status is an answer, and is left for the checks to judge.

using PortugalINE.Indicators: Downloads, _downloader, _user_agent, _meta_url

ine_no_answer(e) = e isa Downloads.RequestError && e.response.status in (0, 403)

# `nothing` if INE answers, otherwise the reason it did not. Downloads.jl allows
# 30 s to connect, so with the defaults this takes at most about 100 seconds.
function ine_unreachable(url = _meta_url("0014580", "EN"); attempts = 2, pause = 10, timeout = 45)
    why = ""
    for i in 1:attempts
        i == 1 || sleep(pause)
        try
            Downloads.download(url, IOBuffer(); headers = ["User-Agent" => _user_agent()],
                               timeout = float(timeout), downloader = _downloader())
            return nothing
        catch e
            e isa Downloads.RequestError || rethrow()
            ine_no_answer(e) || return nothing
            why = sprint(showerror, e)
        end
    end
    return why
end
